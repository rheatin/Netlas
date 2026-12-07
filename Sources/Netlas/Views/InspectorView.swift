import SwiftUI
import UniformTypeIdentifiers

private enum ReminderComposerMode: String, CaseIterable, Identifiable {
    case daysBefore
    case minutesBefore
    case allDayMorning
    case exactDate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .daysBefore: return "提前几天"
        case .minutesBefore: return "日程前分钟"
        case .allDayMorning: return "当天晨间"
        case .exactDate: return "指定时刻"
        }
    }
}

/// Inspector（右侧栏）：选中节点的完整编辑器。
/// 按 Apple HIG macOS 26 Inspector 组织：状态横幅 → 基本信息 → 时间与期限 → 子动作清单 → 阶梯提醒 → 所属案件与层级 → 关联与交集 → 危险区。
struct InspectorView: View {
    @ObservedObject var store: AppStore

    @State private var showDeleteConfirm = false
    @State private var newChecklistTitle = ""
    @State private var showAddReminder = false
    @State private var newScheduleMode: ReminderComposerMode = .daysBefore
    @State private var newDaysBefore = 3
    @State private var newReminderHour = 9
    @State private var newReminderMinute = 0
    @State private var newMinutesBefore = 30
    @State private var newExactDate = Date().addingTimeInterval(3600)
    @State private var newUrgency: ReminderUrgency = .standard
    @State private var newReminderMessage = ""
    @State private var showNewLinkSheet = false
    @State private var editingLink: NodeLink?
    @State private var showDocumentManager = false
    @State private var documentDropTargeted = false

    var body: some View {
        Group {
            if let nodeID = store.selectedNodeID, store.node(with: nodeID) != nil {
                editor(for: nodeID)
            } else {
                ContentUnavailableView {
                    Label("未选中节点", systemImage: "sidebar.right")
                } description: {
                    Text("在提醒总览、网络图、时间轴或侧栏中点选一个节点，即可在此编辑详情。")
                }
                .background(WarmCanvasBackground())
            }
        }
        .onChange(of: store.selectedNodeID) { _, _ in
            resetTransientDrafts()
        }
    }

    private func editor(for nodeID: UUID) -> some View {
        let binding = Binding<Node>(
            get: {
                store.node(with: nodeID) ?? Node(
                    title: "",
                    projectID: store.data.projects.first?.id ?? AppData.huashengProjectID,
                    kind: .task,
                    status: .notStarted,
                    start: Date(),
                    end: Date()
                )
            },
            set: { store.updateNode($0) }
        )
        let node = binding.wrappedValue
        let now = Date()
        let isOverdue = node.isOverdue(relativeTo: now)
        let isStatutoryActive = node.deadlineKind == .statutory && !node.status.isTerminal
        let progress = node.checklistProgress
        let morningHour = store.reminderScheduler.dailyBriefingHour
        let morningMinute = store.reminderScheduler.dailyBriefingMinute
        let sortedReminders = node.reminders.sorted { lhs, rhs in
            let lhsDate = lhs.triggerDate(for: node, morningHour: morningHour, morningMinute: morningMinute)
            let rhsDate = rhs.triggerDate(for: node, morningHour: morningHour, morningMinute: morningMinute)
            if lhsDate != rhsDate { return lhsDate < rhsDate }
            return lhs.message < rhs.message
        }
        let sameCaseParents = sameCaseParentCandidates(for: node)
        let relatedLinks = store.links(involving: nodeID)
        let currentProjectColor = store.project(with: node.projectID)?.color.color ?? .secondary

        return Form {
            if isOverdue || isStatutoryActive {
                Section {
                    deadlineBanner(node: node, isOverdue: isOverdue, now: now)
                }
            }

            // MARK: Section 1 — 基本信息
            Section("基本信息") {
                TextField("标题", text: binding.title)

                Picker("类型", selection: binding.kind) {
                    ForEach(NodeKind.allCases) { kind in
                        Label(kind.label, systemImage: kind.systemImage).tag(kind)
                    }
                }

                Picker("状态", selection: binding.status) {
                    ForEach(NodeStatus.allCases) { status in
                        Label(status.label, systemImage: status.systemImage).tag(status)
                    }
                }

                Picker("期限性质", selection: binding.deadlineKind) {
                    ForEach(DeadlineKind.allCases) { kind in
                        Text(store.vocabulary.deadlineLabel(for: kind)).tag(kind)
                    }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 5) {
                    Text("事项范围与边界")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "",
                        text: scopeSummaryBinding(binding),
                        prompt: Text("例：含一审举证质证，不含司法鉴定"),
                        axis: .vertical
                    )
                    .labelsHidden()
                    .lineLimit(2...4)
                    .textFieldStyle(.plain)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("备注")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "",
                        text: notesBinding(binding),
                        prompt: Text("记录案情要点、经办法官联系记录或复盘备注"),
                        axis: .vertical
                    )
                    .labelsHidden()
                    .lineLimit(2...5)
                    .textFieldStyle(.plain)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1))
                }
            }

            // MARK: Section 2 — 时间与期限
            Section("时间与期限") {
                Toggle("精确到时分", isOn: binding.includesTime)

                DatePicker(
                    "开始",
                    selection: binding.start,
                    displayedComponents: node.includesTime ? [.date, .hourAndMinute] : .date
                )

                DatePicker(
                    "截止",
                    selection: binding.end,
                    displayedComponents: node.includesTime ? [.date, .hourAndMinute] : .date
                )

                if node.deadlineKind == .statutory && node.reminders.isEmpty {
                    Button {
                        var updated = node
                        updated.reminders = ReminderRule.statutorySafetyLadder()
                        store.updateNode(updated)
                    } label: {
                        Label("一键补齐 30/7/1 天防线", systemImage: "shield.lefthalf.filled")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("自动添加硬死线前 30 天、7 天与 1 天的三级提醒")
                }
            }

            // MARK: Section 3 — 子动作清单
            Section {
                ForEach(node.checklist) { item in
                    HStack(spacing: 8) {
                        Button {
                            store.toggleChecklistItem(nodeID: nodeID, itemID: item.id)
                        } label: {
                            Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 15))
                                .foregroundStyle(item.isDone ? Color.green : Color.secondary)
                        }
                        .buttonStyle(.plain)

                        Text(item.title)
                            .font(.system(size: 13))
                            .strikethrough(item.isDone)
                            .foregroundStyle(item.isDone ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Button {
                            store.deleteChecklistItem(nodeID: nodeID, itemID: item.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("删除此子动作")
                    }
                    .padding(.vertical, 1)
                }

                HStack(spacing: 6) {
                    TextField("", text: $newChecklistTitle, prompt: Text("添加子动作，回车确认…"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            submitChecklistItem(nodeID: nodeID)
                        }

                    Button {
                        submitChecklistItem(nodeID: nodeID)
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(trimmedChecklistTitle.isEmpty ? Color.secondary.opacity(0.45) : Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(trimmedChecklistTitle.isEmpty)
                    .help("添加子动作")
                }
            } header: {
                HStack {
                    Text("子动作清单")
                    Spacer()
                    if progress.total > 0 {
                        let allDone = progress.done == progress.total
                        Text("\(progress.done)/\(progress.total)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(allDone ? Color.green : Color.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((allDone ? Color.green : Color.secondary).opacity(0.14), in: Capsule())
                    }
                }
            }

            // MARK: Section 4 — 阶梯提醒
            Section {
                if sortedReminders.isEmpty && !showAddReminder {
                    Text("尚未配置提醒，可点击右上角套用诉讼模板或自定义添加。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ForEach(sortedReminders) { rule in
                    reminderRow(rule: rule, node: node, nodeID: nodeID)
                }

                DisclosureGroup("添加自定义提醒", isExpanded: $showAddReminder) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("提醒方式", selection: $newScheduleMode) {
                            ForEach(ReminderComposerMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        scheduleComposerFields

                        Picker("提醒强度", selection: $newUrgency) {
                            ForEach(ReminderUrgency.allCases) { urgency in
                                Label(urgency.label, systemImage: urgency.systemImage).tag(urgency)
                            }
                        }
                        .pickerStyle(.segmented)

                        TextField("提醒事项", text: $newReminderMessage, prompt: Text("例：核对签章并寄出上诉状"))

                        HStack {
                            Spacer()
                            Button("添加") {
                                submitCustomReminder(nodeID: nodeID)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(trimmedReminderMessage.isEmpty)
                        }
                    }
                    .padding(.top, 6)
                }
            } header: {
                HStack {
                    Text("阶梯提醒")
                    Spacer()
                    Menu {
                        ForEach(store.vocabulary.reminderTemplates) { preset in
                            Button(preset.label) {
                                store.applyReminderTemplate(nodeID: nodeID, preset: preset)
                            }
                        }
                    } label: {
                        Label("套用模板", systemImage: "wand.and.stars")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            // MARK: Section 5 — 关联文档与卷宗
            Section {
                if node.attachments.isEmpty {
                    Text("尚未关联文档。可直接把文件或文件夹拖到此区域。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(node.attachments.prefix(5))) { attachment in
                        documentRow(attachment, nodeID: nodeID)
                    }
                    if node.attachments.count > 5 {
                        Text("另有 \(node.attachments.count - 5) 份文档，可在卷宗管理中查看。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        addDocuments(to: nodeID)
                    } label: {
                        Label("添加文件或文件夹", systemImage: "plus")
                            .font(.caption)
                    }

                    if !node.attachments.isEmpty {
                        Button {
                            showDocumentManager = true
                        } label: {
                            Label("管理卷宗（\(node.attachments.count)）…", systemImage: "folder")
                                .font(.caption)
                        }
                    }
                }

                Text("默认原地引用，改名或移动不断链，移除仅解除关联不删原件")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } header: {
                HStack {
                    Text("关联文档与卷宗")
                    Spacer()
                    if !node.attachments.isEmpty {
                        Text("\(node.attachments.count)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                    }
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $documentDropTargeted) { providers in
                handleDocumentDrop(providers, nodeID: nodeID)
            }
            .overlay {
                if documentDropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            Color.accentColor.opacity(0.7),
                            style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                        )
                }
            }

            // MARK: Section 6 — 所属案件与层级
            Section("所属\(store.vocabulary.projectNoun)与层级") {
                Picker(selection: projectBinding(binding)) {
                    ForEach(store.data.projects) { project in
                        let title = project.isArchived ? "\(project.name)（已归档）" : project.name
                        Text("\(Text("●").foregroundStyle(project.color.color)) \(title)")
                            .tag(project.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(currentProjectColor)
                            .frame(width: 8, height: 8)
                        Text("所属\(store.vocabulary.projectNoun)")
                    }
                }

                Picker("上级节点", selection: binding.parentID) {
                    Text("无（顶层节点）").tag(nil as UUID?)
                    ForEach(sameCaseParents) { candidate in
                        Text(candidate.title).tag(Optional(candidate.id))
                    }
                }
                .disabled(sameCaseParents.isEmpty)
            }

            // MARK: Section 7 — 关联与交集
            Section {
                if relatedLinks.isEmpty {
                    Text("暂无关联节点，可添加先决依赖、共用证据、排期冲突或关联参考。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(relatedLinks) { link in
                        linkCard(link: link, currentNodeID: nodeID)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        showNewLinkSheet = true
                    } label: {
                        Label("添加关联 / 交集", systemImage: "plus")
                    }

                    Button {
                        store.focusInRelationGraph(.node(nodeID))
                    } label: {
                        Label("在关系图谱中聚焦", systemImage: "network")
                    }
                }
            } header: {
                HStack {
                    Text("关联与交集")
                    Spacer()
                    if !relatedLinks.isEmpty {
                        Text("\(relatedLinks.count)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // MARK: Section 8 — 危险区
            Section("危险区") {
                Button("删除节点", role: .destructive) {
                    showDeleteConfirm = true
                }
                .confirmationDialog(
                    "删除「\(node.title)」？",
                    isPresented: $showDeleteConfirm,
                    titleVisibility: .visible
                ) {
                    Button("删除", role: .destructive) {
                        store.deleteNode(nodeID)
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("关联该节点的连线与提醒将被一并移除，子节点将变为顶层节点。此操作无法撤销。")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(WarmCanvasBackground())
        .safeAreaInset(edge: .top, spacing: 0) {
            inspectorHeader
        }
        .navigationTitle("节点详情")
        .sheet(isPresented: $showNewLinkSheet) {
            LinkEditorSheet(store: store, currentNode: node)
        }
        .sheet(item: $editingLink) { link in
            LinkEditorSheet(store: store, currentNode: node, existingLink: link)
        }
        .sheet(isPresented: $showDocumentManager) {
            DocumentManagerSheet(store: store, nodeID: nodeID)
        }
    }

    // MARK: - Subviews

    private var inspectorHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "sidebar.right")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("节点详情")
                .font(.system(size: 12, weight: .semibold))
            Spacer()
            Button {
                store.selectedNodeID = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("收起节点详情")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.5)
        }
    }

    private func deadlineBanner(node: Node, isOverdue: Bool, now: Date) -> some View {
        let tint: Color = isOverdue ? .red : .orange
        let icon = isOverdue ? "exclamationmark.octagon.fill" : DeadlineKind.statutory.systemImage
        let prefix = isOverdue ? "已逾期" : store.vocabulary.hardDeadlineLabel

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(prefix) · \(node.deadlineCountdownLabel(relativeTo: now))")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tint)
                if isOverdue && node.deadlineKind == .statutory {
                    Text("此节点属于\(store.vocabulary.hardDeadlineLabel)，请立即核实程序后果")
                        .font(.caption2)
                        .foregroundStyle(tint.opacity(0.85))
                }
            }

            Spacer()

            if isOverdue && node.deadlineKind == .statutory {
                Text(store.vocabulary.hardDeadlineLabel)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.14), in: Capsule())
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(tint.opacity(0.10))
    }

    private func reminderRow(rule: ReminderRule, node: Node, nodeID: UUID) -> some View {
        let triggerDate = rule.triggerDate(
            for: node,
            morningHour: store.reminderScheduler.dailyBriefingHour,
            morningMinute: store.reminderScheduler.dailyBriefingMinute
        )
        let now = Date()
        let morningHour = store.reminderScheduler.dailyBriefingHour
        let morningMinute = store.reminderScheduler.dailyBriefingMinute
        let escalation = rule.escalationState(
            for: node,
            siblingRules: node.reminders,
            now: now,
            morningHour: morningHour,
            morningMinute: morningMinute
        )
        let isAlarm = rule.effectiveUrgency(
            for: node,
            siblingRules: node.reminders,
            now: now,
            morningHour: morningHour,
            morningMinute: morningMinute
        ) == .alarm

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if isAlarm {
                    HStack(spacing: 3) {
                        Image(systemName: "alarm.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("闹钟")
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(rule.isDismissed ? Color.secondary : Color.red)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((rule.isDismissed ? Color.secondary : Color.red).opacity(0.13), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                }

                if escalation.isEscalated {
                    HStack(spacing: 3) {
                        Image(systemName: "alarm.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("未确认升级")
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                }

                Text(rule.shortOffsetLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(rule.isDismissed ? Color.secondary : Color.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((rule.isDismissed ? Color.secondary : Color.orange).opacity(0.14), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 6)

                if rule.isDismissed {
                    Text("已处理")
                        .font(.caption2)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Menu {
                        ForEach(SnoozeOption.allCases) { option in
                            Button(option.label) {
                                store.snoozeReminder(
                                    nodeID: nodeID,
                                    ruleID: rule.id,
                                    option: option
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("推迟此提醒")

                    Button {
                        store.dismissReminder(nodeID: nodeID, ruleID: rule.id)
                    } label: {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(.green)
                    }
                    .buttonStyle(.plain)
                    .help("标记提醒已处理")
                }

                Button {
                    store.deleteReminder(nodeID: nodeID, ruleID: rule.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("删除此提醒")
            }

            Text(rule.message)
                .font(.system(size: 12.5))
                .foregroundStyle(rule.isDismissed ? .secondary : .primary)
                .strikethrough(rule.isDismissed)

            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(DateFormats.shortWithTime.string(from: triggerDate))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if rule.snoozedUntil != nil {
                    Text("已推迟")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func linkCard(link: NodeLink, currentNodeID: UUID) -> some View {
        let isIncoming = link.targetNodeID == currentNodeID
        let otherNodeID = isIncoming ? link.sourceNodeID : link.targetNodeID
        let otherNode = store.node(with: otherNodeID)
        let otherProject = otherNode.flatMap { store.project(with: $0.projectID) }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(isIncoming ? "来源" : "指向")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: Capsule())

                HStack(spacing: 3) {
                    Image(systemName: link.kind.systemImage)
                        .font(.system(size: 9.5))
                    Text(link.kind.label)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(link.kind == .dependency ? Color.primary : link.kind.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (link.kind == .dependency ? Color.primary : link.kind.color).opacity(0.12),
                    in: Capsule()
                )

                if link.notifyOnSourceDone {
                    HStack(spacing: 3) {
                        Image(systemName: "bell.fill")
                            .font(.system(size: 9))
                        Text("完成联动")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(.indigo)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.indigo.opacity(0.12), in: Capsule())
                }

                Spacer()

                Button {
                    editingLink = link
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("编辑此关联")

                Button {
                    store.deleteLink(link.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("删除此关联")
            }

            Button {
                store.selectedNodeID = otherNodeID
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(otherProject?.color.color ?? .gray)
                            .frame(width: 7, height: 7)
                        if let otherProject {
                            Text(otherProject.name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        Text(otherNode?.title ?? "未知节点")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        if let otherNode {
                            Text(otherNode.status.label)
                                .font(.caption2)
                                .foregroundStyle(otherNode.status.color)
                        }
                    }

                    if !link.note.isEmpty {
                        Text(link.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击跳转至「\(otherNode?.title ?? "关联节点")」")
        }
        .padding(.vertical, 4)
    }

    private func documentRow(_ attachment: DocumentAttachment, nodeID: UUID) -> some View {
        let resolution = DocumentStoreService.resolve(attachment)
        let url: URL? = {
            switch resolution {
            case .available(let url), .stale(let url, _): return url
            case .missing: return nil
            }
        }()
        let isMissing: Bool = {
            if case .missing = resolution { return true }
            return false
        }()

        return HStack(spacing: 8) {
            Image(systemName: attachment.isDirectory ? "folder.fill" : attachment.category.systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(attachment.category.color)
                .frame(width: 17)

            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                if isMissing {
                    Text("已失联 · \(attachment.lastKnownPath)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                } else if attachment.isDirectory {
                    Text("文件夹")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if let url { DocumentStoreService.open(url) }
            }

            Button {
                if let url { QuickLookCoordinator.shared.preview(urls: [url]) }
            } label: {
                Image(systemName: "eye")
            }
            .buttonStyle(.plain)
            .disabled(url == nil)
            .help("Quick Look 预览")

            Button {
                if let url { DocumentStoreService.revealInFinder(url) }
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .disabled(url == nil)
            .help("在 Finder 中显示")

            Button {
                store.deleteAttachment(nodeID: nodeID, attachmentID: attachment.id)
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.plain)
            .help("移除关联（不删除原件）")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
    }

    // MARK: - Helpers & Bindings

    private var trimmedChecklistTitle: String {
        newChecklistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedReminderMessage: String {
        newReminderMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submitChecklistItem(nodeID: UUID) {
        let title = trimmedChecklistTitle
        guard !title.isEmpty else { return }
        store.addChecklistItem(nodeID: nodeID, title: title)
        newChecklistTitle = ""
    }

    private func submitCustomReminder(nodeID: UUID) {
        let message = trimmedReminderMessage
        guard !message.isEmpty else { return }
        let rule = ReminderRule(
            schedule: newSchedule,
            urgency: newUrgency,
            message: message
        )
        store.addReminder(nodeID: nodeID, rule: rule)
        newReminderMessage = ""
        showAddReminder = false
    }

    private var newSchedule: ReminderSchedule {
        switch newScheduleMode {
        case .daysBefore:
            return .daysBefore(days: newDaysBefore, hour: newReminderHour, minute: newReminderMinute)
        case .minutesBefore:
            return .minutesBefore(minutes: newMinutesBefore)
        case .allDayMorning:
            return .allDayMorning
        case .exactDate:
            return .exactDate(newExactDate)
        }
    }

    @ViewBuilder
    private var scheduleComposerFields: some View {
        switch newScheduleMode {
        case .daysBefore:
            Stepper("提前 \(newDaysBefore) 天", value: $newDaysBefore, in: 0...365)

            HStack(spacing: 8) {
                Text("提醒时间")
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("时", selection: $newReminderHour) {
                    ForEach(0..<24, id: \.self) { hour in
                        Text(String(format: "%02d时", hour)).tag(hour)
                    }
                }
                .labelsHidden()
                .frame(width: 74)

                Picker("分", selection: $newReminderMinute) {
                    ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { minute in
                        Text(String(format: "%02d分", minute)).tag(minute)
                    }
                }
                .labelsHidden()
                .frame(width: 74)
            }
        case .minutesBefore:
            HStack(spacing: 6) {
                ForEach([15, 30, 60, 120], id: \.self) { minutes in
                    Button(minutes >= 60 ? "\(minutes / 60)小时" : "\(minutes)分") {
                        newMinutesBefore = minutes
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(newMinutesBefore == minutes ? Color.accentColor : nil)
                }
                Spacer()
            }
            Stepper("日程前 \(newMinutesBefore) 分钟", value: $newMinutesBefore, in: 5...1440, step: 5)
        case .allDayMorning:
            Text("将在截止当天 \(String(format: "%02d:%02d", store.reminderScheduler.dailyBriefingHour, store.reminderScheduler.dailyBriefingMinute)) 合并到每日晨报发送。")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .exactDate:
            DatePicker(
                "提醒时刻",
                selection: $newExactDate,
                displayedComponents: [.date, .hourAndMinute]
            )
        }
    }

    private func addDocuments(to nodeID: UUID) {
        let urls = DocumentStoreService.pickFilesAndFolders()
        guard !urls.isEmpty else { return }
        store.addAttachments(to: nodeID, urls: urls)
    }

    private func handleDocumentDrop(_ providers: [NSItemProvider], nodeID: UUID) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let directURL = item as? URL {
                    url = directURL
                } else if let nsURL = item as? NSURL {
                    url = nsURL as URL
                } else {
                    url = nil
                }
                guard let url else { return }
                DispatchQueue.main.async {
                    store.addAttachments(to: nodeID, urls: [url])
                }
            }
        }
        return true
    }

    private func resetTransientDrafts() {
        newChecklistTitle = ""
        newReminderMessage = ""
        showAddReminder = false
        showNewLinkSheet = false
        editingLink = nil
    }

    private func scopeSummaryBinding(_ node: Binding<Node>) -> Binding<String> {
        Binding(
            get: { node.wrappedValue.scopeSummary ?? "" },
            set: { node.wrappedValue.scopeSummary = $0.isEmpty ? nil : $0 }
        )
    }

    private func notesBinding(_ node: Binding<Node>) -> Binding<String> {
        Binding(
            get: { node.wrappedValue.notes ?? "" },
            set: { node.wrappedValue.notes = $0.isEmpty ? nil : $0 }
        )
    }

    private func projectBinding(_ node: Binding<Node>) -> Binding<UUID> {
        Binding(
            get: { node.wrappedValue.projectID },
            set: { newProjectID in
                var updated = node.wrappedValue
                updated.projectID = newProjectID
                if let parentID = updated.parentID,
                   store.node(with: parentID)?.projectID != newProjectID {
                    updated.parentID = nil
                }
                node.wrappedValue = updated
            }
        )
    }

    private func sameCaseParentCandidates(for node: Node) -> [Node] {
        // 排除自身及其后代，避免形成父子循环。
        var excluded: Set<UUID> = [node.id]
        var stack = [node.id]
        while let current = stack.popLast() {
            for child in store.children(of: current) where excluded.insert(child.id).inserted {
                stack.append(child.id)
            }
        }
        return store.nodes(in: node.projectID).filter { !excluded.contains($0.id) }
    }
}
