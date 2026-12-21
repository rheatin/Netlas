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

private enum InspectorDateField: Hashable {
    case start
    case end
}

private struct InspectorDocumentTaskKey: Equatable {
    let nodeID: UUID
    let attachments: [DocumentAttachment]
}

/// Inspector（右侧抽屉）：选中节点的完整编辑器。
/// 各卡片均为独立 View 类型，避免一个巨型泛型 TupleView 在打开或切换节点时触发昂贵类型解析。
struct InspectorView: View {
    let store: AppStore
    let nodeID: UUID?

    @State private var titleDraft = ""
    @State private var scopeDraft = ""
    @State private var notesDraft = ""
    @State private var isSyncingDrafts = false
    @State private var openDateField: InspectorDateField?

    @MainActor
    init(store: AppStore, nodeID: UUID?) {
        self.store = store
        self.nodeID = nodeID
        let node = nodeID.flatMap { store.node(with: $0) }
        _titleDraft = State(initialValue: node?.title ?? "")
        _scopeDraft = State(initialValue: node?.scopeSummary ?? "")
        _notesDraft = State(initialValue: node?.notes ?? "")
    }

    var body: some View {
        Group {
            if let nodeID, let node = store.node(with: nodeID) {
                editor(node: node, nodeID: nodeID)
            } else {
                unavailableState
            }
        }
    }

    private var unavailableState: some View {
        ContentUnavailableView {
            Label("未选中节点", systemImage: "sidebar.right")
        } description: {
            Text("在提醒总览、网络图、时间轴或侧栏中点选一个节点，即可在此编辑详情。")
        }
        .background(WarmCanvasBackground())
    }

    private func editor(node: Node, nodeID: UUID) -> some View {
        let now = Date()
        let isOverdue = node.isOverdue(relativeTo: now)
        let isStatutoryActive = node.deadlineKind == .statutory && !node.status.isTerminal
        let relatedLinks = store.links(involving: nodeID)
        let currentProject = store.project(with: node.projectID)
        let showPaymentCard = store.data.workspaceTemplate == .legal
            || node.amount != nil
            || node.paymentDirection != nil
            || currentProject?.financials != nil

        return VStack(spacing: 0) {
            InspectorHeaderBar(
                project: currentProject,
                projectNoun: store.vocabulary.projectNoun,
                onOpenDossier: {
                    if let currentProject {
                        store.openCaseDossier(currentProject.id)
                    }
                },
                onClose: {
                    store.selectedNodeID = nil
                }
            )
            .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)
            Divider().opacity(0.45)

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if isOverdue || isStatutoryActive {
                        InspectorDeadlineBanner(store: store, node: node, isOverdue: isOverdue, now: now)
                    }
                    InspectorBasicInfoCard(
                        store: store,
                        node: node,
                        nodeID: nodeID,
                        titleDraft: $titleDraft,
                        scopeDraft: $scopeDraft,
                        notesDraft: $notesDraft
                    )
                    InspectorTimingCard(
                        store: store,
                        node: node,
                        nodeID: nodeID,
                        openDateField: $openDateField
                    )
                    if showPaymentCard {
                        InspectorPaymentCard(
                            store: store,
                            node: node,
                            nodeID: nodeID,
                            currentProject: currentProject
                        )
                    }
                    Group {
                        InspectorChecklistCard(store: store, node: node, nodeID: nodeID)
                        InspectorRemindersCard(store: store, node: node, nodeID: nodeID)
                        InspectorDocumentsCard(store: store, node: node, nodeID: nodeID)
                        InspectorOrganizationCard(store: store, node: node, nodeID: nodeID, currentProject: currentProject)
                        InspectorLinksCard(store: store, node: node, nodeID: nodeID, relatedLinks: relatedLinks)
                        InspectorActivityCard(store: store, node: node, nodeID: nodeID)
                        InspectorDangerCard(store: store, node: node, nodeID: nodeID)
                    }
                }
                .padding(NetlasTheme.Space.s12)
            }
        }
        .background(WarmCanvasBackground())
        .onChange(of: nodeID, initial: true) { _, newID in
            syncDrafts(for: newID)
            openDateField = nil
        }
        .onChange(of: titleDraft) { _, newValue in
            guard !isSyncingDrafts, let current = store.node(with: nodeID), current.title != newValue else { return }
            inspectorUpdateNode(store, nodeID: nodeID, debounced: true) { $0.title = newValue }
        }
        .onChange(of: scopeDraft) { _, newValue in
            guard !isSyncingDrafts else { return }
            let normalized: String? = newValue.isEmpty ? nil : newValue
            guard let current = store.node(with: nodeID), current.scopeSummary != normalized else { return }
            inspectorUpdateNode(store, nodeID: nodeID, debounced: true) { $0.scopeSummary = normalized }
        }
        .onChange(of: notesDraft) { _, newValue in
            guard !isSyncingDrafts else { return }
            let normalized: String? = newValue.isEmpty ? nil : newValue
            guard let current = store.node(with: nodeID), current.notes != normalized else { return }
            inspectorUpdateNode(store, nodeID: nodeID, debounced: true) { $0.notes = normalized }
        }
        .onChange(of: node.title) { _, newValue in
            if titleDraft != newValue { titleDraft = newValue }
        }
        .onChange(of: node.scopeSummary) { _, newValue in
            let normalized = newValue ?? ""
            if scopeDraft != normalized { scopeDraft = normalized }
        }
        .onChange(of: node.notes) { _, newValue in
            let normalized = newValue ?? ""
            if notesDraft != normalized { notesDraft = normalized }
        }
    }

    private func syncDrafts(for newID: UUID?) {
        isSyncingDrafts = true
        defer { isSyncingDrafts = false }
        guard let newID, let node = store.node(with: newID) else {
            titleDraft = ""
            scopeDraft = ""
            notesDraft = ""
            return
        }
        titleDraft = node.title
        scopeDraft = node.scopeSummary ?? ""
        notesDraft = node.notes ?? ""
    }
}

private struct InspectorHeaderBar: View {
    let project: Project?
    let projectNoun: String
    let onOpenDossier: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            if let project {
                Button(action: onOpenDossier) {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        Circle()
                            .fill(project.displayColor)
                            .frame(width: 8, height: 8)
                        Text(project.name)
                            .font(NetlasTheme.TypeScale.bodySmallSemibold)
                            .foregroundStyle(NetlasTheme.Text.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(NetlasTheme.Text.tertiary)
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .subtle,
                    shape: .capsule,
                    horizontalPadding: NetlasTheme.Space.s8,
                    verticalPadding: NetlasTheme.Space.s4
                ))
                .help("查看\(projectNoun)卷宗概览")

                NetlasPill(text: "节点详情", style: .subtle, size: .compact)
            } else {
                Image(systemName: "sidebar.right")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Text("节点详情")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
            }

            Spacer(minLength: NetlasTheme.Space.s6)

            Button(action: onClose) {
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
            .help("收起节点详情")
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(NetlasTheme.Surface.headerBar)
    }
}

private struct InspectorDeadlineBanner: View {
    let store: AppStore
    let node: Node
    let isOverdue: Bool
    let now: Date

    var body: some View {
        let icon = isOverdue ? "exclamationmark.octagon.fill" : DeadlineKind.statutory.systemImage
        let prefix = isOverdue ? "已逾期" : store.vocabulary.hardDeadlineLabel

        let tone = isOverdue ? NetlasTheme.Semantic.overdue : NetlasTheme.Semantic.warning
        HStack(spacing: NetlasTheme.Space.s8) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tone.foreground)

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                Text("\(prefix) · \(node.deadlineCountdownLabel(relativeTo: now))")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .netlasNumeric()
                    .foregroundStyle(tone.foreground)
                if isOverdue && node.deadlineKind == .statutory {
                    Text("此节点属于\(store.vocabulary.hardDeadlineLabel)，请立即核实程序后果")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(tone.foreground.opacity(0.85))
                }
            }

            Spacer(minLength: 0)

            if isOverdue && node.deadlineKind == .statutory {
                NetlasPill(text: store.vocabulary.hardDeadlineLabel, style: .tone(tone), size: .compact)
            }
        }
        .padding(NetlasTheme.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tone.background,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(tone.border, lineWidth: 1)
        }
    }
}

private struct InspectorCard<Content: View>: View {
    let title: String
    let trailing: AnyView?
    let content: Content

    init(_ title: String, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
            HStack(spacing: NetlasTheme.Space.s8) {
                Text(title)
                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Spacer(minLength: 0)
                if let trailing {
                    trailing
                }
            }
            content
        }
        .padding(NetlasTheme.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surface,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }
}

private struct InspectorCountBadge: View {
    let text: String

    var body: some View {
        NetlasPill(text: text, style: .subtle, size: .compact, numeric: true)
    }
}

private struct InspectorFieldLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(NetlasTheme.TypeScale.captionRegular)
            .foregroundStyle(NetlasTheme.Text.secondary)
    }
}

private struct InspectorFieldSurface<Content: View>: View {
    let content: Content
    @Environment(\.isFocused) private var isFocused

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(NetlasTheme.Space.s8)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    .strokeBorder(
                        isFocused ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle,
                        lineWidth: isFocused ? 1.5 : 0.75
                    )
            }
    }
}

private struct InspectorSelectPill: View {
    let systemImage: String
    let text: String
    var tint: Color = .primary

    var body: some View {
        HStack(spacing: NetlasTheme.Space.s4) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(NetlasTheme.Text.secondary)
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s4)
        .background(NetlasTheme.Surface.input, in: Capsule())
        .overlay {
            Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
        .contentShape(Capsule())
    }
}

private struct InspectorBadge: View {
    let icon: String?
    let text: String
    let tint: Color

    var body: some View {
        NetlasPill(text: text, style: .tinted(tint), size: .compact, systemImage: icon)
    }
}

private struct InspectorProgressBadge: View {
    let done: Int
    let total: Int

    var body: some View {
        let allDone = done == total
        NetlasPill(
            text: "\(done)/\(total)",
            style: allDone ? .tone(NetlasTheme.Semantic.success) : .subtle,
            size: .compact,
            numeric: true
        )
    }
}

private struct InspectorPickerRow: View {
    var systemImage: String? = nil
    let label: String
    let isSelected: Bool
    var tint: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 16)
                }
                Text(label)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 12)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s6)
            .background(
                isSelected ? Color.accentColor.opacity(0.10) : Color.clear,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct InspectorBasicInfoCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID
    @Binding var titleDraft: String
    @Binding var scopeDraft: String
    @Binding var notesDraft: String

    @State private var showStatusPopover = false

    private var kindBinding: Binding<NodeKind> {
        Binding(
            get: { node.kind },
            set: { newKind in
                guard node.kind != newKind else { return }
                inspectorUpdateNode(store, nodeID: nodeID) { $0.kind = newKind }
            }
        )
    }

    private var deadlineKindBinding: Binding<DeadlineKind> {
        Binding(
            get: { node.deadlineKind },
            set: { newKind in
                guard node.deadlineKind != newKind else { return }
                inspectorUpdateNode(store, nodeID: nodeID) { $0.deadlineKind = newKind }
            }
        )
    }

    var body: some View {
        InspectorCard("基本信息") {
            InspectorFieldSurface {
                TextField("", text: $titleDraft, prompt: Text("节点标题"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.bodySemibold)
                    .onSubmit { commitTitle() }
            }

            HStack(spacing: NetlasTheme.Space.s8) {
                Button {
                    showStatusPopover = true
                } label: {
                    InspectorSelectPill(
                        systemImage: node.status.systemImage,
                        text: node.status.label,
                        tint: node.status.netlasTone.foreground
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .popover(isPresented: $showStatusPopover, arrowEdge: .bottom) {
                    statusPicker
                }

                CapsuleFilterToggle(
                    title: node.status == .done ? "已完成" : "标记完成",
                    leadingSystemImage: node.status == .done ? "checkmark.circle.fill" : "checkmark.circle",
                    isActive: node.status == .done,
                    accentColor: NetlasTheme.Semantic.success.foreground,
                    iconColor: NetlasTheme.Semantic.success.foreground
                ) {
                    store.setStatus(nodeID, node.status == .done ? .inProgress : .done)
                }
                .help(node.status == .done ? "取消完成，恢复为进行中" : "一键标记此节点为已完成")

                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 5) {
                InspectorFieldLabel(text: "节点类型")
                CapsuleSegmentedPicker(
                    items: NodeKind.allCases.map { .init(value: $0, title: $0.label) },
                    selection: kindBinding
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                InspectorFieldLabel(text: "期限性质")
                CapsuleSegmentedPicker(
                    items: DeadlineKind.allCases.map {
                        .init(value: $0, title: store.vocabulary.deadlineLabel(for: $0))
                    },
                    selection: deadlineKindBinding,
                    accentColor: node.deadlineKind == .statutory
                        ? NetlasTheme.Semantic.warning.foreground
                        : .accentColor
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                InspectorFieldLabel(text: "事项范围与边界")
                InspectorFieldSurface {
                    TextField(
                        "",
                        text: $scopeDraft,
                        prompt: Text("例：含一审举证质证，不含司法鉴定"),
                        axis: .vertical
                    )
                    .labelsHidden()
                    .lineLimit(2...4)
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.bodySmall)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                InspectorFieldLabel(text: "备注")
                InspectorFieldSurface {
                    TextField(
                        "",
                        text: $notesDraft,
                        prompt: Text("记录案情要点、经办法官联系记录或复盘备注"),
                        axis: .vertical
                    )
                    .labelsHidden()
                    .lineLimit(2...5)
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.bodySmall)
                }
            }
        }
    }

    private var statusPicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(NodeStatus.allCases) { status in
                InspectorPickerRow(systemImage: status.systemImage, label: status.label, isSelected: node.status == status, tint: status.netlasTone.foreground) {
                    store.setStatus(nodeID, status)
                    showStatusPopover = false
                }
            }
        }
        .padding(6)
        .frame(width: 180)
    }

    private func commitTitle() {
        guard let current = store.node(with: nodeID), current.title != titleDraft else { return }
        inspectorUpdateNode(store, nodeID: nodeID) { $0.title = titleDraft }
    }
}

private struct InspectorTimingCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID
    @Binding var openDateField: InspectorDateField?

    var body: some View {
        InspectorCard("时间与期限") {
            let includesTime = store.node(with: nodeID)?.includesTime ?? node.includesTime
            Button {
                inspectorUpdateNode(store, nodeID: nodeID) { node in
                    node.includesTime = !includesTime
                }
            } label: {
                HStack(spacing: 7) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(includesTime ? Color.accentColor : NetlasTheme.Control.fill)
                            .frame(width: 15, height: 15)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(
                                includesTime ? Color.accentColor : NetlasTheme.Stroke.standard,
                                lineWidth: 1
                            )
                            .frame(width: 15, height: 15)
                        if includesTime {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    Text("精确到时分")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(.primary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(spacing: 8) {
                InspectorDateRow(
                    store: store,
                    node: node,
                    nodeID: nodeID,
                    field: .start,
                    title: "开始",
                    openDateField: $openDateField
                )
                InspectorDateRow(
                    store: store,
                    node: node,
                    nodeID: nodeID,
                    field: .end,
                    title: "截止",
                    openDateField: $openDateField
                )
            }

            if node.deadlineKind == .statutory && node.reminders.isEmpty {
                Button {
                    inspectorUpdateNode(store, nodeID: nodeID) {
                        $0.reminders = ReminderRule.statutorySafetyLadder()
                    }
                } label: {
                    Label("一键补齐 30/7/1/当日 防线", systemImage: "shield.lefthalf.filled")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("自动添加硬死线前 30 天、7 天、1 天与当日早 9 点的四级提醒")
            }
        }
    }
}

private struct InspectorDateRow: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID
    let field: InspectorDateField
    let title: String
    @Binding var openDateField: InspectorDateField?

    @State private var timeText: String = ""
    @State private var timeTextInvalid = false
    /// 非法提交回退后的文本快照：文本仍等于快照时保持标红，用户一改动即解除。
    @State private var invalidTimeSnapshot: String = ""
    @FocusState private var timeFieldFocused: Bool

    var body: some View {
        let date = field == .start ? node.start : node.end
        let text = node.includesTime
            ? DateFormats.shortWithTime.string(from: date)
            : DateFormats.short.string(from: date)

        HStack(spacing: 6) {
            Text(title)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)

            Button {
                openDateField = field
            } label: {
                HStack(spacing: 5) {
                    Text(text)
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                        .monospacedDigit()
                        .lineLimit(1)
                    Image(systemName: "calendar")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, NetlasTheme.Space.s4)
                .background(NetlasTheme.Surface.input, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: dateEditorBinding, arrowEdge: .trailing) {
                dateEditorPopover
            }

            Spacer(minLength: 0)

            stepDateButton("-1天", days: -1)
            stepDateButton("+1天", days: 1)
        }
    }

    private var dateEditorBinding: Binding<Bool> {
        Binding(
            get: { openDateField == field },
            set: { isOpen in
                if isOpen {
                    openDateField = field
                } else if openDateField == field {
                    openDateField = nil
                }
            }
        )
    }

    private var dateEditorPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(title)日期")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                Spacer()
                Button("完成") {
                    openDateField = nil
                }
                .keyboardShortcut(.defaultAction)
            }

            CalendarDatePicker(selection: dateBinding) {
                openDateField = nil
            }

            if node.includesTime {
                Divider()
                timeEditor
            }
        }
        .padding(12)
        .frame(width: 260)
    }

    private var freshDate: Date {
        guard let current = store.node(with: nodeID) else {
            return field == .start ? node.start : node.end
        }
        return field == .start ? current.start : current.end
    }

    /// 时间行（2026-12-09 重做）：像日历 app 一样给常用时刻预设 chips，时刻可直接
    /// 键入编辑（HH:MM，回车/失焦生效，非法回退并标红），另保留时/分菜单（分钟只列
    /// 疏密档位 + 当前值）。三种入口都经 setTime 回写同一绑定，改一处其余同步刷新。
    private var timeEditor: some View {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: freshDate)
        let currentHour = comps.hour ?? 0
        let currentMinute = comps.minute ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("时间")
                    .font(NetlasTheme.TypeScale.bodySmall)
                    .foregroundStyle(.secondary)
                if timeTextInvalid {
                    Text("格式无效，已还原")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(.red)
                }
                Spacer()
                timeTextField
            }

            presetChips(currentHour: currentHour, currentMinute: currentMinute)

            HStack(spacing: 8) {
                Spacer()
                HourMinutePicker(
                    hour: hourBinding,
                    minute: minuteBinding,
                    minuteOptions: TimeSelection.minuteMenuOptions(currentMinute: currentMinute)
                )
            }
        }
        .onAppear { syncTimeText() }
        .onChange(of: freshDate) { _, _ in
            // 预设/菜单改动后同步文本框；正在键入时不覆盖用户输入。
            if !timeFieldFocused { syncTimeText() }
        }
    }

    private var timeTextField: some View {
        TextField("09:00", text: $timeText)
            .textFieldStyle(.plain)
            .font(NetlasTheme.TypeScale.monoCaption)
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .frame(width: 58)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .strokeBorder(
                        timeTextInvalid
                            ? NetlasTheme.Semantic.overdue.foreground
                            : (timeFieldFocused ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle),
                        lineWidth: timeFieldFocused || timeTextInvalid ? 1.5 : 0.75
                    )
            }
            .focused($timeFieldFocused)
            .onSubmit { commitTimeText() }
            .onChange(of: timeFieldFocused) { _, focused in
                if !focused { commitTimeText() }
            }
            .onChange(of: timeText) { _, newText in
                // 回退赋值本身也会触发 onChange：文本仍等于回退快照时不解除标红，
                // 用户真正改动（或点预设同步了新值）才解除。
                if timeTextInvalid, newText != invalidTimeSnapshot {
                    timeTextInvalid = false
                }
            }
            .help("直接输入时刻，如 9:37，回车生效")
    }

    private func presetChips(currentHour: Int, currentMinute: Int) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3),
            spacing: 6
        ) {
            ForEach(Array(TimeSelection.presets.enumerated()), id: \.offset) { _, preset in
                let isSelected = preset.hour == currentHour && preset.minute == currentMinute
                Button {
                    setTime(hour: preset.hour, minute: preset.minute)
                } label: {
                    Text(TimeSelection.presetLabel(preset))
                        .font(isSelected ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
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
    }

    private func syncTimeText() {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: freshDate)
        timeText = TimeSelection.format(hour: comps.hour ?? 0, minute: comps.minute ?? 0)
        timeTextInvalid = false
    }

    private func commitTimeText() {
        if let parsed = TimeSelection.parse(timeText) {
            timeTextInvalid = false
            setTime(hour: parsed.hour, minute: parsed.minute)
            timeText = TimeSelection.format(hour: parsed.hour, minute: parsed.minute)
        } else {
            // 非法输入：标红提示并回退到当前值，节点时间不改动。
            let comps = Calendar.current.dateComponents([.hour, .minute], from: freshDate)
            let reverted = TimeSelection.format(hour: comps.hour ?? 0, minute: comps.minute ?? 0)
            timeText = reverted
            invalidTimeSnapshot = reverted
            timeTextInvalid = true
        }
    }

    private var hourBinding: Binding<Int> {
        Binding(
            get: { Calendar.current.component(.hour, from: freshDate) },
            set: { setTime(hour: $0) }
        )
    }

    private var minuteBinding: Binding<Int> {
        Binding(
            get: { Calendar.current.component(.minute, from: freshDate) },
            set: { setTime(minute: $0) }
        )
    }

    private func setTime(hour: Int? = nil, minute: Int? = nil) {
        let calendar = Calendar.current
        var comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: freshDate)
        if let hour { comps.hour = hour }
        if let minute { comps.minute = minute }
        comps.second = 0
        guard let newDate = calendar.date(from: comps) else { return }
        inspectorUpdateNode(store, nodeID: nodeID) { node in
            if field == .start {
                node.start = newDate
            } else {
                node.end = newDate
            }
        }
    }

    private var dateBinding: Binding<Date> {
        Binding(
            get: {
                guard let node = store.node(with: nodeID) else { return Date() }
                return field == .start ? node.start : node.end
            },
            set: { newValue in
                guard let current = store.node(with: nodeID) else { return }
                let beforeStart = current.start
                let beforeEnd = current.end
                let wasStatutory = current.deadlineKind == .statutory
                inspectorUpdateNode(store, nodeID: nodeID) { node in
                    if field == .start {
                        node.start = newValue
                    } else {
                        node.end = newValue
                    }
                }
                if wasStatutory,
                   let updated = store.node(with: nodeID),
                   updated.start != beforeStart || updated.end != beforeEnd {
                    showStatutoryDateAdjustedFeedback()
                }
            }
        )
    }

    private func stepDateButton(_ label: String, days: Int) -> some View {
        Button(label) {
            guard let current = store.node(with: nodeID) else { return }
            let calendar = Calendar.current
            var nextStart = current.start
            var nextEnd = current.end
            if field == .start {
                nextStart = calendar.date(byAdding: .day, value: days, to: current.start) ?? current.start
                if nextEnd < nextStart { nextEnd = nextStart }
            } else {
                nextEnd = calendar.date(byAdding: .day, value: days, to: current.end) ?? current.end
                nextEnd = max(current.start, nextEnd)
            }
            let beforeStart = current.start
            let beforeEnd = current.end
            let wasStatutory = current.deadlineKind == .statutory
            store.rescheduleNode(nodeID, start: nextStart, end: nextEnd)
            if wasStatutory,
               let updated = store.node(with: nodeID),
               updated.start != beforeStart || updated.end != beforeEnd {
                showStatutoryDateAdjustedFeedback()
            }
        }
        .buttonStyle(.plain)
        .font(NetlasTheme.TypeScale.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, NetlasTheme.Space.s6)
        .padding(.vertical, NetlasTheme.Space.s2)
        .background(NetlasTheme.Surface.input, in: Capsule())
        .overlay {
            Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    private func showStatutoryDateAdjustedFeedback() {
        store.showFeedback(
            icon: "exclamationmark.triangle.fill",
            tint: NetlasTheme.Semantic.warning.foreground,
            message: "已调整\(store.vocabulary.hardDeadlineLabel)日期",
            canUndo: true,
            duration: 3.5
        )
    }
}

private struct InspectorChecklistCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID

    @State private var newChecklistTitle = ""

    var body: some View {
        let progress = node.checklistProgress
        InspectorCard(
            "子动作清单",
            trailing: progress.total > 0
                ? AnyView(InspectorProgressBadge(done: progress.done, total: progress.total))
                : nil
        ) {
            ForEach(node.checklist) { item in
                HStack(spacing: 8) {
                    Button {
                        store.toggleChecklistItem(nodeID: nodeID, itemID: item.id)
                    } label: {
                        if item.isDone {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(Color.green)
                        } else {
                            Circle()
                                .fill(NetlasTheme.Control.fill)
                                .frame(width: 15, height: 15)
                                .overlay {
                                    Circle()
                                        .strokeBorder(NetlasTheme.Stroke.standard, lineWidth: 1)
                                }
                        }
                    }
                    .buttonStyle(.plain)

                    Text(item.title)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .strikethrough(item.isDone)
                        .foregroundStyle(item.isDone ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        store.deleteChecklistItem(nodeID: nodeID, itemID: item.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(
                        role: .destructiveGhost,
                        shape: .circle,
                        horizontalPadding: 4,
                        verticalPadding: 4
                    ))
                    .help("删除此子动作")
                }
                .padding(.vertical, 1)
            }

            HStack(spacing: 6) {
                InspectorFieldSurface {
                    TextField("", text: $newChecklistTitle, prompt: Text("添加子动作，回车确认…"))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .onSubmit { submitItem() }
                }

                Button {
                    submitItem()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(trimmedTitle.isEmpty ? NetlasTheme.Text.tertiary : Color.accentColor)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: NetlasTheme.Space.s4, verticalPadding: NetlasTheme.Space.s4))
                .disabled(trimmedTitle.isEmpty)
                .help("添加子动作")
            }
        }
        .onChange(of: nodeID) { _, _ in
            newChecklistTitle = ""
        }
    }

    private var trimmedTitle: String {
        newChecklistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submitItem() {
        guard !trimmedTitle.isEmpty else { return }
        store.addChecklistItem(nodeID: nodeID, title: trimmedTitle)
        newChecklistTitle = ""
    }
}

private struct InspectorRemindersCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID

    @State private var showAddReminder = false
    @State private var newScheduleMode: ReminderComposerMode = .daysBefore
    @State private var newDaysBefore = 3
    @State private var newReminderHour = 9
    @State private var newReminderMinute = 0
    @State private var newMinutesBefore = 30
    @State private var newExactDate = Date().addingTimeInterval(3600)
    @State private var newUrgency: ReminderUrgency = .standard
    @State private var newReminderMessage = ""
    @State private var showTemplates = false

    var body: some View {
        InspectorCard("阶梯提醒", trailing: AnyView(templateButton)) {
            if node.reminders.isEmpty && !showAddReminder {
                Text("尚未配置提醒，可点击右上角套用诉讼模板或自定义添加。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(sortedReminders) { rule in
                InspectorReminderRow(store: store, rule: rule, node: node, nodeID: nodeID)
            }

            DisclosureGroup("添加自定义提醒", isExpanded: $showAddReminder) {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 6),
                            GridItem(.flexible(), spacing: 6),
                        ],
                        spacing: 6
                    ) {
                        ForEach(ReminderComposerMode.allCases) { mode in
                            let isSelected = newScheduleMode == mode
                            Button {
                                newScheduleMode = mode
                            } label: {
                                Text(mode.label)
                                    .font(isSelected ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(
                                        isSelected
                                            ? Color.accentColor.opacity(0.18)
                                            : NetlasTheme.Control.fill,
                                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                                    )
                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    scheduleComposerFields

                    VStack(alignment: .leading, spacing: 5) {
                        InspectorFieldLabel(text: "提醒强度")
                        Picker("提醒强度", selection: $newUrgency) {
                            ForEach(ReminderUrgency.allCases) { urgency in
                                Label(urgency.label, systemImage: urgency.systemImage).tag(urgency)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        InspectorFieldLabel(text: "提醒事项")
                        InspectorFieldSurface {
                            TextField("", text: $newReminderMessage, prompt: Text("例：核对签章并寄出上诉状"))
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .font(NetlasTheme.TypeScale.bodySmall)
                        }
                    }

                    HStack {
                        Spacer()
                        Button("添加") {
                            submitCustomReminder()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(trimmedMessage.isEmpty)
                    }
                }
                .padding(.top, 6)
            }
        }
        .onChange(of: nodeID) { _, _ in
            resetComposer()
        }
    }

    private var sortedReminders: [ReminderRule] {
        let morningHour = store.reminderScheduler.dailyBriefingHour
        let morningMinute = store.reminderScheduler.dailyBriefingMinute
        return node.reminders.sorted { lhs, rhs in
            let lhsDate = lhs.triggerDate(for: node, morningHour: morningHour, morningMinute: morningMinute)
            let rhsDate = rhs.triggerDate(for: node, morningHour: morningHour, morningMinute: morningMinute)
            if lhsDate != rhsDate { return lhsDate < rhsDate }
            return lhs.message < rhs.message
        }
    }

    private var templateButton: some View {
        Button {
            showTemplates = true
        } label: {
            Label("套用模板", systemImage: "wand.and.stars")
                .font(.caption)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .popover(isPresented: $showTemplates, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("套用提醒模板")
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    Text("把整套阶梯提醒追加到当前节点，之后可再逐条调整。")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(store.vocabulary.reminderTemplates) { preset in
                        templateRow(preset)
                    }
                }
            }
            .padding(8)
            .frame(width: 252)
        }
    }

    private func templateRow(_ preset: TemplateReminderPreset) -> some View {
        Button {
            store.applyReminderTemplate(nodeID: nodeID, preset: preset)
            showTemplates = false
        } label: {
            HStack(spacing: 9) {
                Image(systemName: templateIcon(for: preset))
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(preset.containsAlarm ? Color.orange : Color.accentColor)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(preset.label)
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                        .foregroundStyle(.primary)
                    Text(preset.summary)
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                NetlasTheme.Surface.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func templateIcon(for preset: TemplateReminderPreset) -> String {
        if preset.id.contains("appeal") { return "arrow.up.doc" }
        if preset.id.contains("preservation") { return "lock.shield" }
        if preset.id.contains("hearing") { return "calendar.badge.clock" }
        if preset.id.contains("evidence") { return "tray.full" }
        return "bell.badge"
    }

    private var trimmedMessage: String {
        newReminderMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submitCustomReminder() {
        guard !trimmedMessage.isEmpty else { return }
        let rule = ReminderRule(
            schedule: newSchedule,
            urgency: newUrgency,
            message: trimmedMessage
        )
        store.addReminder(nodeID: nodeID, rule: rule)
        newReminderMessage = ""
        showAddReminder = false
    }

    private func resetComposer() {
        showAddReminder = false
        newReminderMessage = ""
        showTemplates = false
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
                HourMinutePicker(
                    hour: $newReminderHour,
                    minute: $newReminderMinute,
                    minuteOptions: TimeSelection.minuteMenuOptions(currentMinute: newReminderMinute)
                )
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
}

private struct InspectorReminderRow: View {
    let store: AppStore
    let rule: ReminderRule
    let node: Node
    let nodeID: UUID

    @State private var showSnoozePopover = false

    var body: some View {
        let triggerDate = rule.triggerDate(
            for: node,
            morningHour: store.reminderScheduler.dailyBriefingHour,
            morningMinute: store.reminderScheduler.dailyBriefingMinute
        )
        let now = Date()
        let morningHour = store.reminderScheduler.dailyBriefingHour
        let morningMinute = store.reminderScheduler.dailyBriefingMinute
        let resolved = rule.resolvedUrgency(
            for: node,
            siblingRules: node.reminders,
            now: now,
            morningHour: morningHour,
            morningMinute: morningMinute
        )
        let escalation = resolved.state
        let isAlarm = resolved.urgency == .alarm

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if isAlarm {
                    InspectorBadge(
                        icon: "alarm.fill",
                        text: "闹钟",
                        tint: rule.isDismissed ? .secondary : .red
                    )
                }

                if escalation.isEscalated {
                    InspectorBadge(icon: "alarm.fill", text: "未确认升级", tint: .orange)
                }

                InspectorBadge(
                    icon: nil,
                    text: rule.shortOffsetLabel,
                    tint: rule.isDismissed ? .secondary : .orange
                )

                Spacer(minLength: 6)

                if rule.isDismissed {
                    NetlasPill(text: "已处理", style: .subtle, size: .compact)
                } else {
                    Button {
                        showSnoozePopover = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(NetlasTheme.TypeScale.body)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: NetlasTheme.Space.s4, verticalPadding: NetlasTheme.Space.s4))
                    .fixedSize()
                    .popover(isPresented: $showSnoozePopover, arrowEdge: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(SnoozeOption.allCases) { option in
                                Button(option.label) {
                                    store.snoozeReminder(nodeID: nodeID, ruleID: rule.id, option: option)
                                    showSnoozePopover = false
                                }
                                .buttonStyle(NetlasInteractiveButtonStyle(
                                    role: .ghost,
                                    shape: .roundedRect(NetlasTheme.Radius.sm),
                                    horizontalPadding: NetlasTheme.Space.s8,
                                    verticalPadding: NetlasTheme.Space.s6,
                                    fillsWidth: true
                                ))
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                            }
                        }
                        .padding(6)
                        .frame(width: 180)
                    }
                    .help("推迟此提醒")

                    Button {
                        store.dismissReminder(nodeID: nodeID, ruleID: rule.id)
                    } label: {
                        Image(systemName: "checkmark.circle")
                            .font(NetlasTheme.TypeScale.body)
                            .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: NetlasTheme.Space.s4, verticalPadding: NetlasTheme.Space.s4))
                    .help("标记提醒已处理")
                }

                Button {
                    store.deleteReminder(nodeID: nodeID, ruleID: rule.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .destructiveGhost,
                    shape: .circle,
                    horizontalPadding: 4,
                    verticalPadding: 4
                ))
                .help("删除此提醒")
            }

            Text(rule.message)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(rule.isDismissed ? .secondary : .primary)
                .strikethrough(rule.isDismissed)

            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(DateFormats.shortWithTime.string(from: triggerDate))
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .netlasNumeric()
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .lineLimit(1)
                if rule.snoozedUntil != nil {
                    NetlasPill(text: "已推迟", style: .tone(NetlasTheme.Semantic.info), size: .compact)
                }
            }
        }
        .padding(NetlasTheme.Space.s8)
        .background(
            NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }
}

private struct InspectorDocumentsCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID

    @Environment(\.openURL) private var openURL
    @State private var resolvedDocs: [UUID: ResolvedDocumentState] = [:]
    @State private var showDocumentManager = false
    @State private var documentDropTargeted = false
    @State private var showLinkEditor = false
    @State private var editingLink: DocumentLink?

    var body: some View {
        InspectorCard(
            "关联文档与卷宗",
            trailing: (node.attachments.count + node.documentLinks.count) == 0
                ? nil
                : AnyView(InspectorCountBadge(text: "\(node.attachments.count + node.documentLinks.count)"))
        ) {
            if node.attachments.isEmpty && node.documentLinks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("将本地文件或文件夹拖到此区域，或选择下方添加")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 8) {
                        Button {
                            addDocuments()
                        } label: {
                            Label("添加本地文件…", systemImage: "plus")
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            editingLink = nil
                            showLinkEditor = true
                        } label: {
                            Label("添加云文档链接…", systemImage: "link.badge.plus")
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .background(
                    NetlasTheme.Surface.surfaceSubtle,
                    in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                        .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                }

                Text("默认原地引用，改名或移动不断链，移除仅解除关联不删原件")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                if node.attachments.isEmpty {
                    Text("尚未关联本地文件，可直接拖入此区域。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(node.attachments.prefix(5))) { attachment in
                        documentRow(attachment)
                    }
                    if node.attachments.count > 5 {
                        Text("另有 \(node.attachments.count - 5) 份文档，可在卷宗管理中查看。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        addDocuments()
                    } label: {
                        Label("添加文件或文件夹", systemImage: "plus")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !node.attachments.isEmpty {
                        Button {
                            showDocumentManager = true
                        } label: {
                            Label("管理卷宗（\(node.attachments.count)）…", systemImage: "folder")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Text("默认原地引用，改名或移动不断链，移除仅解除关联不删原件")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                Divider()

                // 文档外链（WPS 金山文档等）：链接式接入，点击用默认浏览器打开。
                HStack(spacing: 6) {
                    Text("文档链接")
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    if !node.documentLinks.isEmpty {
                        InspectorCountBadge(text: "\(node.documentLinks.count)")
                    }
                    Spacer()
                    Button {
                        editingLink = nil
                        showLinkEditor = true
                    } label: {
                        Label("添加链接", systemImage: "link.badge.plus")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if node.documentLinks.isEmpty {
                    Text("还没有文档链接。可把 WPS 金山文档的分享链接贴到这里，点开直达。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(node.documentLinks) { link in
                        documentLinkRow(link)
                    }
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $documentDropTargeted) { providers in
            handleDocumentDrop(providers)
        }
        .overlay {
            if documentDropTargeted {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                    .strokeBorder(
                        Color.accentColor.opacity(0.7),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                    )
            }
        }
        .task(id: documentTaskKey) {
            await resolveDocuments()
        }
        .sheet(isPresented: $showDocumentManager) {
            DocumentManagerSheet(store: store, nodeID: nodeID)
        }
        .sheet(isPresented: $showLinkEditor) {
            DocumentLinkEditorSheet(store: store, nodeID: nodeID, link: editingLink)
        }
        .onChange(of: nodeID) { _, _ in
            resolvedDocs = [:]
            showDocumentManager = false
            documentDropTargeted = false
            showLinkEditor = false
            editingLink = nil
        }
    }

    private func documentLinkRow(_ link: DocumentLink) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(.teal)
                .frame(width: 17)

            VStack(alignment: .leading, spacing: 1) {
                Text(link.name)
                    .font(NetlasTheme.TypeScale.bodyMedium)
                    .lineLimit(1)
                if !link.host.isEmpty {
                    Text(link.host)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Image(systemName: "arrow.up.forward.square")
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let url = link.url {
                openURL(url)
            }
        }
        .contextMenu {
            Button("在浏览器打开") {
                if let url = link.url {
                    openURL(url)
                }
            }
            Button("编辑") {
                editingLink = link
                showLinkEditor = true
            }
            Button("删除链接", role: .destructive) {
                store.deleteDocumentLink(nodeID: nodeID, linkID: link.id)
            }
        }
        .help("点击在浏览器打开；右键可编辑或删除")
    }

    private var documentTaskKey: InspectorDocumentTaskKey {
        InspectorDocumentTaskKey(nodeID: nodeID, attachments: Array(node.attachments.prefix(5)))
    }

    private func documentRow(_ attachment: DocumentAttachment) -> some View {
        let resolution = resolvedDocs[attachment.id]
        let url: URL?
        var isMissing = false
        if let resolution {
            switch resolution {
            case .available(let resolved), .stale(let resolved, _):
                url = resolved
            case .missing:
                url = nil
                isMissing = true
            }
        } else {
            url = attachment.lastKnownPath.isEmpty ? nil : URL(fileURLWithPath: attachment.lastKnownPath)
        }

        return HStack(spacing: 8) {
            Image(systemName: attachment.isDirectory ? "folder.fill" : attachment.category.systemImage)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(attachment.category.color)
                .frame(width: 17)

            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.displayName)
                    .font(NetlasTheme.TypeScale.bodyMedium)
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
            .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: NetlasTheme.Space.s4, verticalPadding: NetlasTheme.Space.s4))
            .disabled(url == nil)
            .help("Quick Look 预览")

            Button {
                if let url { DocumentStoreService.revealInFinder(url) }
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: NetlasTheme.Space.s4, verticalPadding: NetlasTheme.Space.s4))
            .disabled(url == nil)
            .help("在 Finder 中显示")

            Button {
                store.deleteAttachment(nodeID: nodeID, attachmentID: attachment.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .destructiveGhost,
                shape: .circle,
                horizontalPadding: 4,
                verticalPadding: 4
            ))
            .help("移除关联（不删除原件）")
        }
        .font(NetlasTheme.TypeScale.bodySmall)
        .foregroundStyle(.secondary)
    }

    private func resolveDocuments() async {
        let attachments = Array(node.attachments.prefix(5))
        guard !attachments.isEmpty else {
            resolvedDocs = [:]
            return
        }
        let resolutions = await Task.detached(priority: .userInitiated) { () -> [UUID: ResolvedDocumentState] in
            var result: [UUID: ResolvedDocumentState] = [:]
            result.reserveCapacity(attachments.count)
            for attachment in attachments {
                result[attachment.id] = DocumentStoreService.resolve(attachment)
            }
            return result
        }.value
        guard !Task.isCancelled else { return }
        resolvedDocs = resolutions
    }

    private func addDocuments() {
        let urls = DocumentStoreService.pickFilesAndFolders()
        guard !urls.isEmpty else { return }
        store.addAttachments(to: nodeID, urls: urls)
    }

    private func handleDocumentDrop(_ providers: [NSItemProvider]) -> Bool {
        loadDroppedFileURLs(providers) { url in
            store.addAttachments(to: nodeID, urls: [url])
        }
    }
}

private struct InspectorOrganizationCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID
    let currentProject: Project?

    @State private var showProjectPicker = false
    @State private var showProceedingPicker = false
    @State private var showParentPicker = false

    var body: some View {
        let proceedings = currentProject?.proceedings ?? []
        InspectorCard("所属\(store.vocabulary.projectNoun)与层级") {
            HStack(spacing: 8) {
                InspectorFieldLabel(text: "所属\(store.vocabulary.projectNoun)")
                Spacer(minLength: 0)
                Button {
                    showProjectPicker = true
                } label: {
                    InspectorSelectPill(
                        systemImage: "briefcase.fill",
                        text: currentProject?.name ?? "选择\(store.vocabulary.projectNoun)",
                        tint: currentProject?.displayColor ?? .secondary
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .popover(isPresented: $showProjectPicker, arrowEdge: .bottom) {
                    projectPicker
                }
            }

            if !proceedings.isEmpty {
                Divider().opacity(0.3)

                HStack(spacing: 8) {
                    InspectorFieldLabel(text: "所属程序")
                    Spacer(minLength: 0)
                    Button {
                        showProceedingPicker = true
                    } label: {
                        InspectorSelectPill(
                            systemImage: "scale.3d",
                            text: selectedProceedingLabel(in: proceedings),
                            tint: node.proceedingID == nil ? .secondary : (currentProject?.displayColor ?? .accentColor)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .popover(isPresented: $showProceedingPicker, arrowEdge: .bottom) {
                        proceedingPicker(proceedings)
                    }
                }
            }

            Divider().opacity(0.3)

            HStack(spacing: 8) {
                InspectorFieldLabel(text: "上级节点")
                Spacer(minLength: 0)
                Button {
                    showParentPicker = true
                } label: {
                    InspectorSelectPill(
                        systemImage: "arrow.turn.up.right",
                        text: node.parentID.flatMap { store.node(with: $0)?.title } ?? "无（顶层节点）",
                        tint: .secondary
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .popover(isPresented: $showParentPicker, arrowEdge: .bottom) {
                    parentPicker
                }
            }
        }
    }

    private func selectedProceedingLabel(in proceedings: [CaseProceeding]) -> String {
        guard let pid = node.proceedingID,
              let matched = proceedings.first(where: { $0.id == pid }) else {
            return "未指定"
        }
        return proceedingDisplayLabel(matched)
    }

    private func proceedingDisplayLabel(_ proceeding: CaseProceeding) -> String {
        if let docket = proceeding.caseNumber.trimmedNonEmpty {
            return "\(proceeding.stage.label) · \(docket)"
        }
        return proceeding.stage.label
    }

    private func proceedingPicker(_ proceedings: [CaseProceeding]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                InspectorPickerRow(label: "未指定", isSelected: node.proceedingID == nil) {
                    setProceeding(nil)
                    showProceedingPicker = false
                }
                Divider()
                ForEach(proceedings) { proceeding in
                    InspectorPickerRow(
                        label: proceedingDisplayLabel(proceeding),
                        isSelected: node.proceedingID == proceeding.id
                    ) {
                        setProceeding(proceeding.id)
                        showProceedingPicker = false
                    }
                }
            }
            .padding(6)
        }
        .frame(width: 260, height: min(300, CGFloat(proceedings.count + 1) * 34 + 18))
    }

    private var projectPicker: some View {
        let active = store.data.projects.filter { !$0.isArchived }
        let archived = store.data.projects.filter(\.isArchived)
        let items: [SearchablePickerItem<UUID>] = (active + archived).map { project in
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

        return SearchablePickerPopover(
            items: items,
            selectedID: node.projectID,
            searchPlaceholder: "搜索\(store.vocabulary.projectNoun)名称、档案号、案号或法院…",
            emptyText: "未找到匹配的\(store.vocabulary.projectNoun)",
            width: 300,
            maxListHeight: 300,
            onSelect: { selectedID in
                setProject(selectedID)
            },
            onDismiss: {
                showProjectPicker = false
            }
        )
    }

    private var parentPicker: some View {
        let candidates = sameCaseParentCandidates(store: store, for: node)
        return ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                InspectorPickerRow(label: "无（顶层节点）", isSelected: node.parentID == nil) {
                    setParent(nil)
                    showParentPicker = false
                }
                if !candidates.isEmpty { Divider() }
                ForEach(candidates) { candidate in
                    InspectorPickerRow(label: candidate.title, isSelected: node.parentID == candidate.id) {
                        setParent(candidate.id)
                        showParentPicker = false
                    }
                }
            }
            .padding(6)
        }
        .frame(width: 250, height: min(340, CGFloat(candidates.count + 1) * 34 + 18))
    }

    private func setProject(_ projectID: UUID) {
        inspectorUpdateNode(store, nodeID: nodeID) { node in
            guard node.projectID != projectID else { return }
            node.projectID = projectID
            node.proceedingID = nil
            if let parentID = node.parentID,
               store.node(with: parentID)?.projectID != projectID {
                node.parentID = nil
            }
        }
    }

    private func setProceeding(_ proceedingID: UUID?) {
        inspectorUpdateNode(store, nodeID: nodeID) { $0.proceedingID = proceedingID }
    }

    private func setParent(_ parentID: UUID?) {
        inspectorUpdateNode(store, nodeID: nodeID) { $0.parentID = parentID }
    }
}

private struct InspectorPaymentCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID
    let currentProject: Project?

    @State private var amountText: String = ""
    @State private var isSyncingAmount = false
    @State private var isExpanded = false
    @State private var showInstallmentSheet = false
    @FocusState private var isAmountFocused: Bool

    private var hasPaymentData: Bool {
        node.amount != nil || node.paymentDirection != nil
    }

    var body: some View {
        Group {
            if !hasPaymentData && !isExpanded {
                HStack(spacing: 6) {
                    Text("款项与分期")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        isExpanded = true
                    } label: {
                        Label("添加款项", systemImage: "plus")
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        showInstallmentSheet = true
                    } label: {
                        Text("批量生成分期…")
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("按月批量生成分期收款/付款里程碑，单步 ⌘Z 可撤销")
                }
                .padding(.vertical, NetlasTheme.Space.s8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                InspectorCard(
                    "款项与分期履行",
                    trailing: !hasPaymentData
                        ? AnyView(
                            Button("收起") {
                                isExpanded = false
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        )
                        : nil
                ) {
                    VStack(alignment: .leading, spacing: 5) {
                        InspectorFieldLabel(text: "收付方向")
                        HStack(spacing: 2) {
                            directionPill(label: "无", direction: nil, tint: .secondary)
                            directionPill(label: PaymentDirection.receivable.label, direction: .receivable, tint: .green)
                            directionPill(label: PaymentDirection.payable.label, direction: .payable, tint: .orange)
                        }
                        .padding(2)
                        .background(NetlasTheme.Control.fill, in: Capsule())
                        .fixedSize()
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        InspectorFieldLabel(text: "金额(元)")
                        InspectorFieldSurface {
                            HStack(spacing: 5) {
                                Text("¥")
                                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                    .foregroundStyle(.secondary)
                                TextField("", text: $amountText, prompt: Text("例：50000"))
                                    .labelsHidden()
                                    .textFieldStyle(.plain)
                                    .font(NetlasTheme.TypeScale.bodyMedium)
                                    .monospacedDigit()
                                    .focused($isAmountFocused)
                                    .onSubmit { commitAmount() }
                                if !amountText.isEmpty {
                                    Button {
                                        amountText = ""
                                        commitAmount()
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                                    .help("清除金额")
                                }
                            }
                        }
                    }

                    HStack {
                        Button {
                            showInstallmentSheet = true
                        } label: {
                            Label("批量生成分期节点…", systemImage: "calendar.badge.plus")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("按月批量生成分期收款/付款里程碑，单步 ⌘Z 可撤销")

                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .onChange(of: nodeID, initial: true) { _, _ in
            syncAmountFromNode()
            isExpanded = false
            showInstallmentSheet = false
        }
        .onChange(of: node.amount) { _, _ in
            if !isAmountFocused {
                syncAmountFromNode()
            }
        }
        .onChange(of: isAmountFocused) { _, focused in
            if !focused {
                commitAmount()
            }
        }
        .sheet(isPresented: $showInstallmentSheet) {
            InstallmentGeneratorSheet(
                store: store,
                projectID: node.projectID,
                currentProject: currentProject,
                defaultProceedingID: node.proceedingID ?? currentProject?.currentProceedingID,
                defaultDirection: node.paymentDirection ?? currentProject?.financials?.direction ?? .receivable,
                defaultFirstDueDate: node.end
            )
        }
    }

    private func directionPill(label: String, direction: PaymentDirection?, tint: Color) -> some View {
        let isActive = node.paymentDirection == direction
        return Button {
            inspectorUpdateNode(store, nodeID: nodeID) { $0.paymentDirection = direction }
        } label: {
            Text(label)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    isActive ? tint.opacity(direction == nil ? 0.16 : 0.20) : Color.clear,
                    in: Capsule()
                )
                .foregroundStyle(isActive ? (direction == nil ? .primary : tint) : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func syncAmountFromNode() {
        isSyncingAmount = true
        defer { isSyncingAmount = false }
        let value = store.node(with: nodeID)?.amount ?? node.amount
        if let value, value.isFinite, value >= 0 {
            amountText = value.rounded() == value && value < 1e15
                ? String(format: "%.0f", value)
                : String(format: "%.2f", value)
        } else {
            amountText = ""
        }
    }

    private func commitAmount() {
        guard !isSyncingAmount else { return }
        let cleaned = amountText
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed: Double?
        if cleaned.isEmpty {
            parsed = nil
        } else if let value = Double(cleaned), value.isFinite, value >= 0 {
            parsed = value
        } else {
            syncAmountFromNode()
            return
        }
        guard store.node(with: nodeID)?.amount != parsed else { return }
        inspectorUpdateNode(store, nodeID: nodeID) { $0.amount = parsed }
        syncAmountFromNode()
    }
}

private struct InstallmentGeneratorSheet: View {
    let store: AppStore
    let projectID: UUID
    let currentProject: Project?

    @Environment(\.dismiss) private var dismiss

    @State private var titlePrefix: String = "分期履行"
    @State private var firstDueDate: Date
    @State private var showFirstDatePopover = false
    @State private var periodCount: Int = 12
    @State private var periodCountText: String = "12"
    @State private var dayOfMonth: Int = 25
    @State private var dayOfMonthText: String = "25"
    @State private var amountText: String = "10000"
    @State private var direction: PaymentDirection
    @State private var selectedProceedingID: UUID?

    init(
        store: AppStore,
        projectID: UUID,
        currentProject: Project?,
        defaultProceedingID: UUID?,
        defaultDirection: PaymentDirection,
        defaultFirstDueDate: Date
    ) {
        self.store = store
        self.projectID = projectID
        self.currentProject = currentProject
        _firstDueDate = State(initialValue: defaultFirstDueDate)
        _direction = State(initialValue: defaultDirection)
        _selectedProceedingID = State(initialValue: defaultProceedingID)
    }

    private var parsedAmount: Double? {
        let cleaned = amountText
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(cleaned), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private var parsedPeriodCount: Int? {
        guard let v = Int(periodCountText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (2...120).contains(v) else { return nil }
        return v
    }

    private var parsedDayOfMonth: Int? {
        guard let v = Int(dayOfMonthText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...31).contains(v) else { return nil }
        return v
    }

    private var canGenerate: Bool {
        parsedPeriodCount != nil && parsedDayOfMonth != nil && parsedAmount != nil
    }

    private var previewDates: (first: Date, last: Date)? {
        guard let validPeriods = parsedPeriodCount, let validDay = parsedDayOfMonth else {
            return nil
        }
        let nodes = InstallmentPlanGenerator.generateNodes(
            projectID: projectID,
            proceedingID: selectedProceedingID,
            titlePrefix: titlePrefix,
            firstDueDate: firstDueDate,
            periodCount: validPeriods,
            dayOfMonth: validDay,
            amountPerPeriod: parsedAmount ?? 0,
            direction: direction
        )
        guard let first = nodes.first?.start, let last = nodes.last?.start else { return nil }
        return (first, last)
    }

    var body: some View {
        let proceedings = currentProject?.proceedings ?? []
        ModalSheetChrome {
            VStack(alignment: .leading, spacing: 2) {
                Text("批量生成分期节点")
                    .font(.headline)
                Text("按月批量生成法定死线里程碑节点，支持 ⌘Z 一次整体撤销。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } content: {
            Form {
                Section("分期参数") {
                    TextField("标题前缀", text: $titlePrefix, prompt: Text("例：分期履行 / 调解付款"))

                    HStack {
                        Text("首期日期")
                        Spacer()
                        Button {
                            showFirstDatePopover = true
                        } label: {
                            HStack(spacing: 5) {
                                Text(DateFormats.fullDay.string(from: firstDueDate))
                                    .monospacedDigit()
                                Image(systemName: "calendar")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.bordered)
                        .popover(isPresented: $showFirstDatePopover, arrowEdge: .bottom) {
                            CalendarDatePicker(selection: $firstDueDate) {
                                showFirstDatePopover = false
                            }
                            .padding(12)
                            .frame(width: 260)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("总期数 (2–120)")
                            Spacer()
                            compactNumericField(
                                placeholder: "12",
                                text: $periodCountText,
                                isInvalid: parsedPeriodCount == nil
                            ) {
                                applyPeriodCountText()
                            }
                            Stepper("", value: $periodCount, in: 2...120)
                                .labelsHidden()
                        }
                        if parsedPeriodCount == nil {
                            Text("请输入 2–120 之间的整数")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("每月履行日 (1–31)")
                            Spacer()
                            compactNumericField(
                                placeholder: "25",
                                text: $dayOfMonthText,
                                isInvalid: parsedDayOfMonth == nil
                            ) {
                                applyDayOfMonthText()
                            }
                            Stepper("", value: $dayOfMonth, in: 1...31)
                                .labelsHidden()
                        }
                        if parsedDayOfMonth == nil {
                            Text("请输入 1–31 之间的整数")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }

                    TextField("每期金额(元)", text: $amountText, prompt: Text("例：10000"))
                        .monospacedDigit()

                    Picker("收付方向", selection: $direction) {
                        ForEach(PaymentDirection.allCases) { dir in
                            Text(dir.label).tag(dir)
                        }
                    }
                    .pickerStyle(.segmented)

                    if !proceedings.isEmpty {
                        Picker("所属程序", selection: $selectedProceedingID) {
                            Text("未指定").tag(nil as UUID?)
                            ForEach(proceedings) { proc in
                                let label = proc.caseNumber.trimmedNonEmpty.map { "\(proc.stage.label) · \($0)" }
                                    ?? proc.stage.label
                                Text(label).tag(Optional(proc.id))
                            }
                        }
                    }
                }

                if let range = previewDates, let perAmount = parsedAmount, let validPeriods = parsedPeriodCount {
                    Section("生成预览") {
                        let total = perAmount * Double(validPeriods)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("首期 \(XlsxReader.formatDateYMD(range.first)) → 末期 \(XlsxReader.formatDateYMD(range.last))")
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .monospacedDigit()
                            Text("\(direction.label)共 \(validPeriods) 期，合计 ¥\(formatTotal(total))（遇小月自动顺延至月末）")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .netlasNumeric()
                                .foregroundStyle(NetlasTheme.Text.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        } footer: {
            ModalSheetConfirmFooter(
                primaryTitle: parsedPeriodCount.map { "生成 \($0) 期节点" } ?? "生成分期节点",
                primaryDisabled: !canGenerate,
                onCancel: { dismiss() },
                onPrimary: generate
            )
        }
        .frame(width: 430)
        .frame(maxHeight: 560)
        .onChange(of: periodCount) { _, newValue in
            let str = "\(newValue)"
            if periodCountText != str { periodCountText = str }
        }
        .onChange(of: periodCountText) { _, newValue in
            if let v = Int(newValue.trimmingCharacters(in: .whitespacesAndNewlines)), (2...120).contains(v) {
                periodCount = v
            }
        }
        .onChange(of: dayOfMonth) { _, newValue in
            let str = "\(newValue)"
            if dayOfMonthText != str { dayOfMonthText = str }
        }
        .onChange(of: dayOfMonthText) { _, newValue in
            if let v = Int(newValue.trimmingCharacters(in: .whitespacesAndNewlines)), (1...31).contains(v) {
                dayOfMonth = v
            }
        }
    }

    private func compactNumericField(
        placeholder: String,
        text: Binding<String>,
        isInvalid: Bool,
        onSubmit: @escaping () -> Void
    ) -> some View {
        TextField("", text: text, prompt: Text(placeholder))
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 56)
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s4)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .strokeBorder(
                        isInvalid ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Stroke.subtle,
                        lineWidth: isInvalid ? 1.5 : 0.75
                    )
            }
            .onSubmit(onSubmit)
    }

    private func applyPeriodCountText() {
        if let v = Int(periodCountText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            periodCount = min(max(v, 2), 120)
        }
        periodCountText = "\(periodCount)"
    }

    private func applyDayOfMonthText() {
        if let v = Int(dayOfMonthText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            dayOfMonth = min(max(v, 1), 31)
        }
        dayOfMonthText = "\(dayOfMonth)"
    }

    private func formatTotal(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = value.rounded() == value ? 0 : 2
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    private func generate() {
        guard let validPeriods = parsedPeriodCount,
              let validDay = parsedDayOfMonth,
              let amount = parsedAmount else { return }
        _ = store.generateInstallmentNodes(
            projectID: projectID,
            proceedingID: selectedProceedingID,
            titlePrefix: titlePrefix,
            firstDueDate: firstDueDate,
            periodCount: validPeriods,
            dayOfMonth: validDay,
            amountPerPeriod: amount,
            direction: direction
        )
        dismiss()
    }
}

private struct InspectorLinksCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID
    let relatedLinks: [NodeLink]

    @State private var showNewLinkSheet = false
    @State private var editingLink: NodeLink?

    var body: some View {
        InspectorCard(
            "关联与交集",
            trailing: relatedLinks.isEmpty
                ? nil
                : AnyView(InspectorCountBadge(text: "\(relatedLinks.count)"))
        ) {
            if relatedLinks.isEmpty {
                Text("暂无关联节点，可添加先决依赖、共用证据、排期冲突或关联参考。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(relatedLinks) { link in
                    InspectorLinkRow(
                        store: store,
                        link: link,
                        currentNodeID: nodeID,
                        onEdit: { editingLink = link }
                    )
                }
            }

            HStack(spacing: 8) {
                Button {
                    showNewLinkSheet = true
                } label: {
                    Label("添加关联 / 交集", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    store.focusInRelationGraph(.node(nodeID))
                } label: {
                    Label("在关系图谱中聚焦", systemImage: "network")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .font(.caption)
        }
        .sheet(isPresented: $showNewLinkSheet) {
            LinkEditorSheet(store: store, currentNode: node)
        }
        .sheet(item: $editingLink) { link in
            LinkEditorSheet(store: store, currentNode: node, existingLink: link)
        }
        .onChange(of: nodeID) { _, _ in
            showNewLinkSheet = false
            editingLink = nil
        }
    }
}

private struct InspectorLinkRow: View {
    let store: AppStore
    let link: NodeLink
    let currentNodeID: UUID
    let onEdit: () -> Void

    var body: some View {
        let isIncoming = link.targetNodeID == currentNodeID
        let otherNodeID = isIncoming ? link.sourceNodeID : link.targetNodeID
        let otherNode = store.node(with: otherNodeID)
        let otherProject = otherNode.flatMap { store.project(with: $0.projectID) }

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                NetlasPill(
                    text: isIncoming ? "来源" : "指向",
                    style: .subtle,
                    size: .compact
                )

                InspectorBadge(
                    icon: link.kind.systemImage,
                    text: link.kind.label,
                    tint: link.kind == .dependency ? .primary : link.kind.color
                )

                if link.notifyOnSourceDone {
                    InspectorBadge(icon: "bell.fill", text: "完成联动", tint: .indigo)
                }

                Spacer(minLength: 0)

                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: NetlasTheme.Space.s4, verticalPadding: NetlasTheme.Space.s4))
                .help("编辑此关联")

                Button {
                    store.deleteLink(link.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .destructiveGhost,
                    shape: .circle,
                    horizontalPadding: 4,
                    verticalPadding: 4
                ))
                .help("删除此关联")
            }

            Button {
                store.selectedNodeID = otherNodeID
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(otherProject?.displayColor ?? .gray)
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
                            .font(NetlasTheme.TypeScale.bodySmallSemibold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if let otherNode {
                            NetlasPill(
                                text: otherNode.status.label,
                                style: .tone(otherNode.status.netlasTone),
                                size: .compact
                            )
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
        .padding(NetlasTheme.Space.s8)
        .background(
            NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }
}

private struct InspectorActivityCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID

    @State private var isExpanded = false

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    var body: some View {
        let _ = store.auditStore.auditRevision
        let allEntityEntries = store.auditStore.entries(forEntityID: nodeID)
        let totalCount = allEntityEntries.count
        let recentEntries = Array(allEntityEntries.prefix(5))

        InspectorCard(
            "变动记录",
            trailing: totalCount > 0 ? AnyView(
                Button("全部 (\(totalCount))") {
                    store.openActivityLog(projectID: node.projectID, entityID: nodeID)
                }
                .buttonStyle(.plain)
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color.accentColor)
            ) : nil
        ) {
            if let latest = recentEntries.first {
                let latestActor = resolvedAuditActor(for: latest.actor, in: store.operatorStore)
                let firstEntryFields: [AuditFieldChange] = latest.isRedacted
                    ? []
                    : (latest.changes
                        .first(where: { $0.entityID == nodeID })?
                        .fieldChanges
                        .filter { !$0.isSecondarySystemDetail } ?? [])
                let canShowExpandHint = recentEntries.count > 1 || !firstEntryFields.isEmpty

                if !isExpanded {
                    Button {
                        withAnimation(NetlasTheme.Motion.snap) {
                            isExpanded = true
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: NetlasTheme.Space.s6) {
                                OperatorAvatarBadge(
                                    initials: latestActor.initials,
                                    colorHex: latestActor.avatarColorHex,
                                    isSystem: latest.actor.isSystem,
                                    size: 16
                                )
                                Text(latestActor.displayName)
                                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                                    .foregroundStyle(NetlasTheme.Text.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(Self.shortTimeFormatter.string(from: latest.recordedAt))
                                    .font(NetlasTheme.TypeScale.captionRegular)
                                    .monospacedDigit()
                                    .foregroundStyle(NetlasTheme.Text.tertiary)
                                if canShowExpandHint {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(NetlasTheme.Text.secondary)
                                }
                            }

                            Text(latest.summary)
                                .font(NetlasTheme.TypeScale.bodySmall)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(canShowExpandHint ? "展开最近 \(recentEntries.count) 条变动" : "查看详情与还原入口")
                } else {
                    Button {
                        withAnimation(NetlasTheme.Motion.snap) {
                            isExpanded = false
                        }
                    } label: {
                        HStack(spacing: NetlasTheme.Space.s4) {
                            Text("收起最近变动 ▴")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                        ForEach(recentEntries) { entry in
                            activityEntryRow(entry)
                        }
                    }
                    .padding(.top, 2)
                }
            } else {
                Text("暂无变动记录")
                    .font(NetlasTheme.TypeScale.bodySmall)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
            }
        }
        .onChange(of: nodeID) { _, _ in
            isExpanded = false
        }
    }

    private func activityEntryRow(_ entry: AuditLogEntry) -> some View {
        let actor = resolvedAuditActor(for: entry.actor, in: store.operatorStore)
        let entityFields = entry.changes
            .first(where: { $0.entityID == nodeID })?
            .fieldChanges
            .filter { !$0.isSecondarySystemDetail } ?? []

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: NetlasTheme.Space.s6) {
                OperatorAvatarBadge(
                    initials: actor.initials,
                    colorHex: actor.avatarColorHex,
                    isSystem: entry.actor.isSystem,
                    size: 16
                )
                if let orig = actor.historicalNameIfRenamed {
                    Text(actor.displayName)
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)
                        .help("记录时原始署名：\(orig)")
                } else {
                    Text(actor.displayName)
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(Self.shortTimeFormatter.string(from: entry.recordedAt))
                    .font(NetlasTheme.TypeScale.captionCompactRegular)
                    .monospacedDigit()
                    .foregroundStyle(NetlasTheme.Text.tertiary)
            }

            Text(entry.summary)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)

            if !entry.isRedacted && !entityFields.isEmpty {
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
                    ForEach(Array(entityFields.prefix(3).enumerated()), id: \.offset) { _, field in
                        let oldText = field.oldValue ?? "未设置"
                        let newText = field.newValue ?? "已清空"
                        if oldText.count > 20 || newText.count > 20 {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(field.fieldLabel)
                                    .font(NetlasTheme.TypeScale.caption)
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                    .fixedSize(horizontal: true, vertical: false)
                                HStack(spacing: NetlasTheme.Space.s4) {
                                    Text(oldText)
                                        .font(NetlasTheme.TypeScale.captionRegular)
                                        .monospacedDigit()
                                        .foregroundStyle(NetlasTheme.Text.tertiary)
                                        .lineLimit(2)
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 9))
                                        .foregroundStyle(NetlasTheme.Text.tertiary)
                                    Text(newText)
                                        .font(NetlasTheme.TypeScale.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(NetlasTheme.Text.primary)
                                        .lineLimit(2)
                                }
                            }
                        } else {
                            HStack(spacing: NetlasTheme.Space.s4) {
                                Text(field.fieldLabel)
                                    .font(NetlasTheme.TypeScale.captionRegular)
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(oldText)
                                    .font(NetlasTheme.TypeScale.captionRegular)
                                    .monospacedDigit()
                                    .foregroundStyle(NetlasTheme.Text.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(NetlasTheme.Text.tertiary)
                                Text(newText)
                                    .font(NetlasTheme.TypeScale.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(NetlasTheme.Text.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                    }
                }
            }

            Button {
                store.openActivityLog(
                    projectID: node.projectID,
                    entityID: nodeID,
                    highlightEntryID: entry.id
                )
            } label: {
                Text("在操作记录中查看 / 还原 →")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
        .padding(NetlasTheme.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }
}

private struct InspectorDangerCard: View {
    let store: AppStore
    let node: Node
    let nodeID: UUID

    @State private var showDeleteConfirm = false

    var body: some View {
        HStack {
            Spacer()
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label("删除此节点", systemImage: "trash")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .destructive,
                shape: .capsule,
                horizontalPadding: NetlasTheme.Space.s12,
                verticalPadding: NetlasTheme.Space.s6
            ))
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
                Text("关联该节点的连线与提醒将被一并移除，子节点将变为顶层节点。可使用 ⌘Z 撤销。")
            }
            Spacer()
        }
        .padding(.top, 4)
        .padding(.bottom, 8)
    }
}

@MainActor
private func inspectorUpdateNode(
    _ store: AppStore,
    nodeID: UUID,
    debounced: Bool = false,
    _ mutate: (inout Node) -> Void
) {
    guard var node = store.node(with: nodeID) else { return }
    mutate(&node)
    store.updateNode(node, debounced: debounced)
}

@MainActor
private func sameCaseParentCandidates(store: AppStore, for node: Node) -> [Node] {
    // 排除自身及其后代（含经由 .dependency 向下可达的节点），避免形成父子/依赖混合循环。
    var excluded: Set<UUID> = [node.id]
    var stack = [node.id]
    while let current = stack.popLast() {
        for child in store.children(of: current) where excluded.insert(child.id).inserted {
            stack.append(child.id)
        }
        for link in store.links(from: current) where link.kind == .dependency {
            if excluded.insert(link.targetNodeID).inserted {
                stack.append(link.targetNodeID)
            }
        }
    }
    return store.nodes(in: node.projectID).filter { !excluded.contains($0.id) }
}
