import SwiftUI

/// 解析审计操作人快照的当前展示信息：若对应本机协作身份仍存在，则显示其最新姓名、职务与头像色，并附带重命名前的原始署名提示。
@MainActor
func resolvedAuditActor(
    for snapshot: AuditActorSnapshot,
    in operatorStore: OperatorProfileStore
) -> (displayName: String, roleTitle: String?, avatarColorHex: String, initials: String, historicalNameIfRenamed: String?) {
    if !snapshot.isSystem,
       let live = operatorStore.operators.first(where: { $0.id == snapshot.actorID }) {
        let historical = (live.displayName != snapshot.displayName) ? snapshot.displayName : nil
        return (
            displayName: live.displayName,
            roleTitle: live.roleTitle ?? snapshot.roleTitle,
            avatarColorHex: live.avatarColorHex,
            initials: live.initials,
            historicalNameIfRenamed: historical
        )
    }
    return (
        displayName: snapshot.displayName,
        roleTitle: snapshot.roleTitle,
        avatarColorHex: snapshot.avatarColorHex,
        initials: snapshot.initials,
        historicalNameIfRenamed: nil
    )
}

/// 将十六进制色值转为 SwiftUI Color（复用模型层的 RGBHex，避免重复定义扩展）。
func operatorAvatarColor(hex: String, isSystem: Bool = false) -> Color {
    if isSystem {
        return Color(red: 0.42, green: 0.45, blue: 0.50)
    }
    if let rgb = RGBHex.components(from: hex) {
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
    return Color(red: 0.23, green: 0.43, blue: 0.65)
}

/// 圆形操作人头像徽章（用于侧栏底坞、操作记录卡片、Inspector 与设置页）。
struct OperatorAvatarBadge: View {
    let initials: String
    let colorHex: String
    var isSystem: Bool = false
    var size: CGFloat = 20

    init(initials: String, colorHex: String, isSystem: Bool = false, size: CGFloat = 20) {
        self.initials = initials
        self.colorHex = colorHex
        self.isSystem = isSystem
        self.size = size
    }

    init(identity: OperatorIdentity, size: CGFloat = 20) {
        self.initials = identity.initials
        self.colorHex = identity.avatarColorHex
        self.isSystem = false
        self.size = size
    }

    init(actor: AuditActorSnapshot, size: CGFloat = 20) {
        self.initials = actor.initials
        self.colorHex = actor.avatarColorHex
        self.isSystem = actor.isSystem
        self.size = size
    }

    private var fontSize: CGFloat {
        if initials.count >= 2 {
            return min(max((size * 0.43).rounded(), 9), 11)
        }
        return min(max((size * 0.50).rounded(), 9), 12)
    }

    var body: some View {
        let fillColor = operatorAvatarColor(hex: colorHex, isSystem: isSystem)
        ZStack {
            Circle()
                .fill(fillColor)

            Text(initials)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(width: size, height: size)
        .overlay {
            if isSystem {
                Circle()
                    .strokeBorder(NetlasTheme.Stroke.standard, lineWidth: 1)
            } else {
                Circle()
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
            }
        }
    }
}

/// 双署名审计与 AI 工作台底栏共用的 AI 代理角色紧凑胶囊徽章。
struct DelegatedAIActorBadge: View {
    let delegated: AuditDelegatedActorSnapshot
    var compact: Bool = true

    @Environment(\.colorScheme) private var colorScheme

    private var tintColor: Color {
        operatorAvatarColor(hex: delegated.avatarColorHex)
    }

    private var helpText: String {
        let model = delegated.modelIdentifier.trimmedNonEmpty ?? "默认模型"
        let provider = delegated.providerKind.trimmedNonEmpty ?? "AI"
        let roleSuffix = delegated.roleTitle.trimmedNonEmpty.map { "（\($0)）" } ?? ""
        return "由 AI 角色「\(delegated.displayName)\(roleSuffix)」辅助提议 · \(provider) / \(model)"
    }

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: compact ? 3 : 4) {
            Image(systemName: "sparkles")
                .font(.system(size: compact ? 9 : 10, weight: .semibold))
            Text(delegated.displayName)
                .font(compact ? NetlasTheme.TypeScale.captionCompact : NetlasTheme.TypeScale.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            if !compact, let model = delegated.modelIdentifier.trimmedNonEmpty {
                Text("· \(model)")
                    .font(NetlasTheme.TypeScale.captionCompactRegular)
                    .foregroundStyle(tintColor.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .foregroundStyle(tintColor)
        .padding(.horizontal, compact ? 5 : 7)
        .padding(.vertical, compact ? 2 : 3)
        .background(tintColor.opacity(isDark ? 0.18 : 0.12), in: Capsule())
        .overlay {
            Capsule().strokeBorder(tintColor.opacity(isDark ? 0.40 : 0.30), lineWidth: 0.75)
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(helpText)
    }
}

/// 侧栏底部浮动 Liquid Glass 底坞内无边框操作人身份触发行。
struct SidebarOperatorProfileButton: View {
    let store: AppStore

    @State private var isHovered = false

    var body: some View {
        @Bindable var bindableStore = store
        let current = store.operatorStore.currentOperator
        let isConfirmed = store.operatorStore.hasConfirmedIdentity

        Button {
            store.showOperatorPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                OperatorAvatarBadge(identity: current, size: 20)
                    .overlay(alignment: .topTrailing) {
                        if !isConfirmed {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 5, height: 5)
                                .overlay {
                                    Circle()
                                        .stroke(NetlasTheme.Surface.surface, lineWidth: 1)
                                }
                                .offset(x: 1.5, y: -1.5)
                        }
                    }

                Text(current.displayName)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isHovered || store.showOperatorPopover ? NetlasTheme.Text.secondary : NetlasTheme.Text.tertiary)
            }
            .padding(.leading, 3)
            .padding(.trailing, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(store.showOperatorPopover ? NetlasTheme.Control.hover : (isHovered ? NetlasTheme.Control.fill : .clear))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(NetlasTheme.Motion.hover, value: isHovered)
        .help(isConfirmed ? "当前操作人：\(current.displayLabel) — 点击修改或切换身份" : "当前操作署名：\(current.displayName) — 点击自定义姓名与职务")
        .popover(isPresented: $bindableStore.showOperatorPopover, arrowEdge: .top) {
            OperatorIdentityPopover(store: store)
        }
    }
}

/// 操作人弹出面板：编辑署名 + 快速职务 + 切换/新增本机协作身份。
struct OperatorIdentityPopover: View {
    private enum FocusField: Hashable {
        case currentName
        case newName
    }

    let store: AppStore

    @State private var nameDraft = ""
    @State private var roleDraft = ""
    @State private var colorHexDraft = OperatorIdentity.presetColorHexes[0]
    @State private var showAddForm = false
    @State private var newOperatorName = ""
    @State private var newOperatorRole = ""
    @State private var pendingDeleteOperator: OperatorIdentity?
    @FocusState private var focusedField: FocusField?

    private var current: OperatorIdentity {
        store.operatorStore.currentOperator
    }

    private var normalizedNameDraft: String {
        nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedRoleDraft: String? {
        roleDraft.trimmedNonEmpty
    }

    private var isDirty: Bool {
        normalizedNameDraft != current.displayName
            || normalizedRoleDraft != current.roleTitle?.trimmedNonEmpty
            || colorHexDraft != current.avatarColorHex
    }

    private var canSaveCurrent: Bool {
        !normalizedNameDraft.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Section 1 — 当前操作人设置
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: NetlasTheme.Space.s8) {
                    OperatorAvatarBadge(
                        initials: OperatorIdentity.makeInitials(from: normalizedNameDraft.isEmpty ? current.displayName : normalizedNameDraft),
                        colorHex: colorHexDraft,
                        size: 28
                    )

                    VStack(alignment: .leading, spacing: 1) {
                        Text("当前操作人")
                            .font(NetlasTheme.TypeScale.bodySemibold)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        Text("你的每次新建、改期、状态变更与还原都会自动署名")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                    Text("姓名 / 称呼")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    TextField("如：张律师、李助理", text: $nameDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .focused($focusedField, equals: .currentName)
                        .onSubmit { saveCurrent() }
                }

                VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                    Text("角色 / 职务（选填）")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    TextField("如：主办律师", text: $roleDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .onSubmit { saveCurrent() }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(OperatorIdentity.roleSuggestions(for: store.data.workspaceTemplate), id: \.self) { role in
                                let selected = roleDraft.trimmedNonEmpty == role
                                Button {
                                    roleDraft = selected ? "" : role
                                } label: {
                                    Text(role)
                                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? Color.accentColor : NetlasTheme.Text.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(
                                            selected ? Color.accentColor.opacity(0.14) : NetlasTheme.Control.fill,
                                            in: Capsule()
                                        )
                                        .overlay {
                                            Capsule()
                                                .strokeBorder(
                                                    selected ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                                                    lineWidth: 0.75
                                                )
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                    Text("头像标识色")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    HStack(spacing: NetlasTheme.Space.s8) {
                        ForEach(OperatorIdentity.presetColorHexes, id: \.self) { hex in
                            let selected = colorHexDraft == hex
                            Button {
                                colorHexDraft = hex
                            } label: {
                                Circle()
                                    .fill(operatorAvatarColor(hex: hex))
                                    .frame(width: 20, height: 20)
                                    .overlay {
                                        if selected {
                                            Circle()
                                                .strokeBorder(NetlasTheme.Text.primary, lineWidth: 2)
                                                .padding(-2.5)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack {
                    if !store.operatorStore.hasConfirmedIdentity || isDirty {
                        Button("保存并确认身份") {
                            saveCurrent()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!canSaveCurrent)
                    } else {
                        Label("已生效", systemImage: "checkmark.circle.fill")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                    }
                    Spacer()
                }
            }

            Divider()

            // Section 2 — 本机协作身份切换
            VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                HStack {
                    Text("本机协作身份切换")
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    Spacer()
                    Button {
                        withAnimation(NetlasTheme.Motion.snap) {
                            showAddForm.toggle()
                        }
                    } label: {
                        Text(showAddForm ? "收起" : "+ 新增身份…")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                if store.operatorStore.operators.count > 1 {
                    VStack(spacing: NetlasTheme.Space.s4) {
                        ForEach(store.operatorStore.operators) { op in
                            operatorSwitchRow(op)
                        }
                    }
                } else if !showAddForm {
                    Text("多人共用本机或交接班时，可新增多个身份一键切换。")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                }

                if let pendingDelete = pendingDeleteOperator {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        Text("移除「\(pendingDelete.displayName)」？历史记录保留原署名")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Text.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("取消") {
                            pendingDeleteOperator = nil
                        }
                        .controlSize(.small)
                        .fixedSize()
                        Button("确认移除", role: .destructive) {
                            _ = store.operatorStore.deleteOperator(id: pendingDelete.id)
                            pendingDeleteOperator = nil
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        .fixedSize()
                    }
                    .padding(NetlasTheme.Space.s8)
                    .background(
                        NetlasTheme.Semantic.overdue.background,
                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                            .strokeBorder(NetlasTheme.Semantic.overdue.border, lineWidth: 0.75)
                    }
                }

                if showAddForm {
                    VStack(alignment: .leading, spacing: 7) {
                        TextField("新姓名（如：王助理）", text: $newOperatorName)
                            .textFieldStyle(.roundedBorder)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .focused($focusedField, equals: .newName)
                            .onSubmit { addNewOperator() }

                        HStack(spacing: NetlasTheme.Space.s6) {
                            TextField("职务（选填）", text: $newOperatorRole)
                                .textFieldStyle(.roundedBorder)
                                .font(NetlasTheme.TypeScale.bodySmall)
                                .onSubmit { addNewOperator() }

                            Button("添加并切换") {
                                addNewOperator()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(newOperatorName.trimmedNonEmpty == nil)
                        }
                    }
                    .padding(9)
                    .background(
                        NetlasTheme.Surface.surfaceSubtle,
                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                            .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 1)
                    }
                }
            }

            Divider()

            // Footer
            HStack {
                Button {
                    autoSaveIfDirty()
                    store.showOperatorPopover = false
                    store.openActivityLog()
                } label: {
                    Label("打开操作记录（⌘7）", systemImage: "clock.arrow.circlepath")
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)

                Spacer()
            }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear {
            syncDraftsFromCurrent()
            DispatchQueue.main.async {
                focusedField = .currentName
            }
        }
        .onDisappear {
            autoSaveIfDirty()
        }
        .onChange(of: showAddForm) { _, isOpen in
            if isOpen {
                DispatchQueue.main.async {
                    focusedField = .newName
                }
            }
        }
        .onChange(of: store.operatorStore.currentOperator) { _, _ in
            syncDraftsFromCurrent()
        }
    }

    private func operatorSwitchRow(_ op: OperatorIdentity) -> some View {
        let isActive = op.id == store.operatorStore.currentOperatorID
        return HStack(spacing: NetlasTheme.Space.s8) {
            Button {
                autoSaveIfDirty()
                pendingDeleteOperator = nil
                _ = store.operatorStore.selectOperator(id: op.id)
                syncDraftsFromCurrent()
            } label: {
                HStack(spacing: NetlasTheme.Space.s8) {
                    OperatorAvatarBadge(identity: op, size: 20)
                    Text(op.displayName)
                        .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)
                    if let role = op.roleTitle?.trimmedNonEmpty {
                        NetlasPill(text: role, style: .subtle, size: .compact, shrinkable: true)
                    }
                    Spacer(minLength: 4)
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if store.operatorStore.operators.count > 1 {
                Button {
                    pendingDeleteOperator = op
                } label: {
                    Image(systemName: "trash")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(pendingDeleteOperator?.id == op.id ? AnyShapeStyle(NetlasTheme.Semantic.overdue.foreground) : AnyShapeStyle(NetlasTheme.Text.tertiary))
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .destructiveGhost,
                    shape: .circle,
                    horizontalPadding: 4,
                    verticalPadding: 4
                ))
                .help("移除此本机操作身份")
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, 5)
        .background(
            isActive ? Color.accentColor.opacity(0.10) : NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isActive ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                    lineWidth: 0.75
                )
        }
    }

    private func syncDraftsFromCurrent() {
        nameDraft = current.displayName
        roleDraft = current.roleTitle ?? ""
        colorHexDraft = current.avatarColorHex
    }

    private func autoSaveIfDirty() {
        guard isDirty && canSaveCurrent else { return }
        _ = store.operatorStore.renameCurrentOperator(
            displayName: normalizedNameDraft,
            roleTitle: normalizedRoleDraft,
            avatarColorHex: colorHexDraft
        )
        syncDraftsFromCurrent()
    }

    private func saveCurrent() {
        guard canSaveCurrent else { return }
        _ = store.operatorStore.renameCurrentOperator(
            displayName: normalizedNameDraft,
            roleTitle: normalizedRoleDraft,
            avatarColorHex: colorHexDraft
        )
        store.showOperatorPopover = false
    }

    private func addNewOperator() {
        guard let trimmed = newOperatorName.trimmedNonEmpty else { return }
        autoSaveIfDirty()
        if store.operatorStore.addOperator(
            displayName: trimmed,
            roleTitle: newOperatorRole.trimmedNonEmpty,
            selectImmediately: true
        ) != nil {
            newOperatorName = ""
            newOperatorRole = ""
            showAddForm = false
            pendingDeleteOperator = nil
            syncDraftsFromCurrent()
        }
    }
}

/// 偏好设置 Tab 0 内的「当前操作人与本机协作身份」卡片。
struct OperatorSettingsCard: View {
    let store: AppStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var nameDraft = ""
    @State private var roleDraft = ""
    @State private var colorHexDraft = OperatorIdentity.presetColorHexes[0]
    @State private var newName = ""
    @State private var newRole = ""
    @State private var showAddRow = false
    @State private var pendingDeleteOperator: OperatorIdentity?

    private var current: OperatorIdentity {
        store.operatorStore.currentOperator
    }

    private var normalizedName: String {
        nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDirty: Bool {
        normalizedName != current.displayName
            || roleDraft.trimmedNonEmpty != current.roleTitle?.trimmedNonEmpty
            || colorHexDraft != current.avatarColorHex
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: NetlasTheme.Space.s8) {
                Label("当前操作人与署名身份", systemImage: "person.badge.shield.checkmark.fill")
                    .font(NetlasTheme.TypeScale.bodySemibold)
                Spacer()
                if !store.operatorStore.hasConfirmedIdentity {
                    NetlasPill(text: "待确认", style: .tone(NetlasTheme.Semantic.warning), size: .compact)
                } else {
                    NetlasPill(text: "已署名生效", style: .tone(NetlasTheme.Semantic.success), size: .compact)
                }
            }

            Text("工作区内所有新建、改期、状态变更与定向还原都会记录当前操作人姓名，便于团队交接与复盘追责。")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 10) {
                OperatorAvatarBadge(
                    initials: OperatorIdentity.makeInitials(from: normalizedName.isEmpty ? current.displayName : normalizedName),
                    colorHex: colorHexDraft,
                    size: 32
                )
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        TextField("姓名 / 称呼", text: $nameDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .onSubmit { saveCurrent() }

                        TextField("角色 / 职务（选填）", text: $roleDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .onSubmit { saveCurrent() }

                        Button(!store.operatorStore.hasConfirmedIdentity || isDirty ? "保存确认" : "已保存") {
                            saveCurrent()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(normalizedName.isEmpty || (store.operatorStore.hasConfirmedIdentity && !isDirty))
                    }

                    HStack(spacing: NetlasTheme.Space.s6) {
                        ForEach(OperatorIdentity.presetColorHexes, id: \.self) { hex in
                            Button {
                                colorHexDraft = hex
                            } label: {
                                Circle()
                                    .fill(operatorAvatarColor(hex: hex))
                                    .frame(width: 16, height: 16)
                                    .overlay {
                                        if colorHexDraft == hex {
                                            Circle()
                                                .strokeBorder(NetlasTheme.Text.primary, lineWidth: 1.75)
                                                .padding(-2)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 6)

                        Menu("常用职务") {
                            ForEach(OperatorIdentity.roleSuggestions(for: store.data.workspaceTemplate), id: \.self) { role in
                                Button(role) { roleDraft = role }
                            }
                        }
                        .controlSize(.small)
                        .font(NetlasTheme.TypeScale.caption)
                    }
                }
            }

            Divider()

            HStack(spacing: NetlasTheme.Space.s6) {
                Text("本机操作身份（\(store.operatorStore.operators.count)）")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Spacer()
                Button(showAddRow ? "取消新增" : "+ 新增协作身份…") {
                    showAddRow.toggle()
                }
                .buttonStyle(.plain)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(Color.accentColor)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: NetlasTheme.Space.s8) {
                    ForEach(store.operatorStore.operators) { op in
                        let isActive = op.id == store.operatorStore.currentOperatorID
                        HStack(spacing: 10) {
                            Button {
                                autoSaveIfDirty()
                                pendingDeleteOperator = nil
                                _ = store.operatorStore.selectOperator(id: op.id)
                                syncDrafts()
                            } label: {
                                HStack(spacing: 5) {
                                    OperatorAvatarBadge(identity: op, size: 16)
                                    Text(op.displayLabel)
                                        .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                                        .foregroundStyle(isActive ? Color.accentColor : NetlasTheme.Text.primary)
                                        .lineLimit(1)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if store.operatorStore.operators.count > 1 {
                                Button {
                                    pendingDeleteOperator = op
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(NetlasTheme.TypeScale.caption)
                                        .foregroundStyle(pendingDeleteOperator?.id == op.id ? AnyShapeStyle(NetlasTheme.Semantic.overdue.foreground) : AnyShapeStyle(NetlasTheme.Text.tertiary))
                                        .frame(width: 16, height: 16)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .help("移除此操作身份")
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            isActive ? Color.accentColor.opacity(0.12) : NetlasTheme.Control.fill,
                            in: Capsule()
                        )
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    isActive ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                                    lineWidth: 0.75
                                )
                        }
                    }
                }
            }

            if let pendingDelete = pendingDeleteOperator {
                HStack(spacing: NetlasTheme.Space.s8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                    Text("确认移除本机操作身份「\(pendingDelete.displayName)」？既有操作记录将保留其原署名。")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button("取消") {
                        pendingDeleteOperator = nil
                    }
                    .controlSize(.small)
                    .fixedSize()
                    Button("确认移除", role: .destructive) {
                        _ = store.operatorStore.deleteOperator(id: pendingDelete.id)
                        pendingDeleteOperator = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(9)
                .background(
                    NetlasTheme.Semantic.overdue.background,
                    in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                        .strokeBorder(NetlasTheme.Semantic.overdue.border, lineWidth: 0.75)
                }
            }

            if showAddRow {
                HStack(spacing: NetlasTheme.Space.s8) {
                    TextField("新操作人姓名", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .onSubmit { addCollaborator() }
                    TextField("职务（选填）", text: $newRole)
                        .textFieldStyle(.roundedBorder)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .onSubmit { addCollaborator() }
                    Button("添加并切换") {
                        addCollaborator()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newName.trimmedNonEmpty == nil)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surfaceRaised.opacity(colorScheme == .dark ? 0.68 : 0.82),
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.14 : 0.80),
                            NetlasTheme.Stroke.subtle,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        }
        .onAppear { syncDrafts() }
        .onDisappear { autoSaveIfDirty() }
        .onChange(of: store.operatorStore.currentOperator) { _, _ in
            syncDrafts()
        }
    }

    private func syncDrafts() {
        nameDraft = current.displayName
        roleDraft = current.roleTitle ?? ""
        colorHexDraft = current.avatarColorHex
    }

    private func autoSaveIfDirty() {
        guard isDirty && !normalizedName.isEmpty else { return }
        saveCurrent()
    }

    private func saveCurrent() {
        guard !normalizedName.isEmpty else { return }
        _ = store.operatorStore.renameCurrentOperator(
            displayName: normalizedName,
            roleTitle: roleDraft.trimmedNonEmpty,
            avatarColorHex: colorHexDraft
        )
        syncDrafts()
    }

    private func addCollaborator() {
        guard let trimmed = newName.trimmedNonEmpty else { return }
        autoSaveIfDirty()
        if store.operatorStore.addOperator(
            displayName: trimmed,
            roleTitle: newRole.trimmedNonEmpty,
            selectImmediately: true
        ) != nil {
            newName = ""
            newRole = ""
            showAddRow = false
            syncDrafts()
        }
    }
}
