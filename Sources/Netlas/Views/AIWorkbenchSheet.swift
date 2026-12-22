import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AIWorkbenchSheet: View {
    private enum ProposalListMode: String, CaseIterable, Identifiable {
        case clustered
        case riskSorted

        var id: String { rawValue }
        var title: String {
            switch self {
            case .clustered: return "按归属案件聚类"
            case .riskSorted: return "按风险优先级排序"
            }
        }
    }

    private enum PreviewTab: String, CaseIterable, Identifiable {
        case image
        case text

        var id: String { rawValue }
        var title: String {
            switch self {
            case .image: return "原件图像"
            case .text: return "识别文本"
            }
        }
    }

    let store: AppStore
    var onRequestClose: (() -> Void)? = nil
    var onLayoutModeChange: ((Bool) -> Void)? = nil

    @EnvironmentObject private var updater: UpdateService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var quickTextDraft = ""
    @FocusState private var isComposerFocused: Bool
    @State private var selectedSourceItemID: UUID?
    @State private var previewPageNumber: Int = 1
    @State private var previewTab: PreviewTab = .image
    @State private var activeGrounding: AIGroundedSpan?
    @State private var listMode: ProposalListMode = .clustered
    @State private var isDropTargeted = false
    @State private var commitErrorMessage: String?

    private var controller: AIIngestionController { store.aiController }
    private var profileStore: AIProfileStore { store.aiProfileStore }

    private var isExpandedMode: Bool {
        !controller.sourceItems.isEmpty || !controller.proposals.isEmpty
    }

    private var selectedSourceItem: AIIngestionSourceItem? {
        if let id = selectedSourceItemID,
           let matched = controller.sourceItems.first(where: { $0.id == id }) {
            return matched
        }
        return controller.sourceItems.first
    }

    private var selectedProposals: [AIExtractionProposal] {
        controller.proposals.filter(\.isSelected)
    }

    private var blockerSummaryText: String? {
        let selected = selectedProposals
        guard !selected.isEmpty else { return nil }
        let missingAnchorCount = selected.filter(\.hasMissingStatutoryAnchor).count
        if missingAnchorCount > 0 {
            return "\(missingAnchorCount) 项提案缺少法定起算基准日"
        }
        let unresolvedCount = selected.filter(\.hasUnresolvedDisambiguation).count
        if unresolvedCount > 0 {
            return "\(unresolvedCount) 项提案待人工确认归属或字段冲突"
        }
        let missingNameCount = selected.filter {
            $0.selectedIntent != .draftNoticeOnly
                && $0.targetChoice == .createNewCase
                && $0.proposedProject?.name.trimmedNonEmpty == nil
        }.count
        if missingNameCount > 0 {
            return "\(missingNameCount) 项新建案件缺少名称"
        }
        return nil
    }

    private var activePrivacyMode: AIPrivacyMode {
        controller.useOfflineHeuristicOnly
            ? .localOffline
            : (profileStore.activeEndpoint?.privacyMode ?? .localOffline)
    }

    private var activeStatusTone: NetlasTone {
        switch activePrivacyMode {
        case .localOffline: return NetlasTheme.Semantic.success
        case .cloudRedactedPII: return NetlasTheme.Semantic.info
        case .cloudRawTextOnly, .cloudFullMultimodal: return NetlasTheme.Semantic.warning
        }
    }

    private var activeStatusShortLabel: String {
        if controller.useOfflineHeuristicOnly {
            return "纯本地规则"
        }
        let ep = profileStore.activeEndpoint
        let modelOrName = ep?.selectedModel.trimmedNonEmpty
            ?? ep?.name.trimmedNonEmpty
            ?? "未配置端点"
        return "\(modelOrName) · \(activePrivacyMode.shortBadge)"
    }

    private var previewDelegatedActor: AuditDelegatedActorSnapshot {
        let role: AIRoleProfile = {
            if let firstSelected = selectedProposals.first,
               let found = profileStore.roleProfiles.first(where: { $0.id == firstSelected.assignedRoleID }) {
                return found
            }
            return profileStore.selectedRoleProfile
        }()
        let endpoint = profileStore.resolvedEndpoint(for: role)
        let allOffline = controller.useOfflineHeuristicOnly
            || (!controller.sourceItems.isEmpty && controller.sourceItems.allSatisfy(\.usedOfflineFallback))
        let provider = allOffline
            ? "localOfflineRuleEngine"
            : (endpoint?.protocolKind.rawValue ?? "openAICompatible")
        let model = allOffline
            ? "LocalHeuristicEngine"
            : (role.preferredModelOverride.trimmedNonEmpty
                ?? endpoint?.selectedModel.trimmedNonEmpty
                ?? endpoint?.discoveredModels.first?.trimmedNonEmpty
                ?? "未配置模型")
        return role.makeDelegatedActorSnapshot(
            providerKind: provider,
            modelIdentifier: model,
            sourceCount: max(1, controller.sourceItems.count)
        )
    }

    private var shellShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
    }

    var body: some View {
        Group {
            if isExpandedMode {
                expandedWorkbenchBody
            } else {
                compactAmbientBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                shellShape.fill(.ultraThinMaterial)
                shellShape.fill(
                    NetlasTheme.Surface.surfaceRaised.opacity(colorScheme == .dark ? 0.58 : 0.72)
                )
            }
        }
        .glassEffect(.regular, in: shellShape)
        .clipShape(shellShape)
        .overlay {
            shellShape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.16 : 0.75),
                        NetlasTheme.Stroke.subtle,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
        }
        .overlay {
            if isDropTargeted {
                shellShape
                    .fill(Color.accentColor.opacity(0.06))
                    .overlay {
                        shellShape.strokeBorder(Color.accentColor.opacity(0.88), lineWidth: 2)
                    }
                    .allowsHitTesting(false)
            }
        }
        .animation(NetlasTheme.Motion.hover, value: isDropTargeted)
        .onDrop(of: AppStore.aiAcceptedDropTypes, isTargeted: $isDropTargeted) { providers in
            store.handleAIDrop(providers: providers, lockingProjectID: controller.lockedProjectID)
        }
        .onAppear {
            onLayoutModeChange?(isExpandedMode)
            if !isExpandedMode {
                isComposerFocused = true
            }
        }
        .onChange(of: isExpandedMode) { _, expanded in
            onLayoutModeChange?(expanded)
        }
        .onChange(of: controller.sourceItems.count) { _, _ in
            if selectedSourceItemID == nil || !controller.sourceItems.contains(where: { $0.id == selectedSourceItemID }) {
                selectedSourceItemID = controller.sourceItems.first?.id
                previewPageNumber = 1
            }
        }
        .onChange(of: selectedSourceItemID) { _, _ in
            previewPageNumber = 1
            if let item = selectedSourceItem {
                let hasImage = item.pastedImagePNGData != nil
                    || !(item.prepared?.previewJPEGDataByPage.isEmpty ?? true)
                previewTab = hasImage ? .image : .text
            }
        }
    }

    // MARK: - Compact Ambient Mode

    private var compactAmbientBody: some View {
        let hasDraftText = quickTextDraft.trimmedNonEmpty != nil

        return VStack(spacing: 0) {
            Capsule()
                .fill(NetlasTheme.Text.tertiary.opacity(0.32))
                .frame(width: 34, height: 4)
                .padding(.top, 8)
                .padding(.bottom, 6)

            HStack(spacing: NetlasTheme.Space.s8) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("AI 助手")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.primary)
                }

                compactStatusPill

                if let lockedID = controller.lockedProjectID,
                   let lockedProject = store.project(with: lockedID) {
                    lockedCasePill(lockedProject, maxWidth: 112)
                }

                Spacer(minLength: NetlasTheme.Space.s4)

                settingsGearButton
                closeCircleButton
            }
            .padding(.horizontal, NetlasTheme.Space.s16)
            .padding(.bottom, NetlasTheme.Space.s12)

            VStack(spacing: 0) {
                TextField(
                    "直接拖入或粘贴文本、截图、发票、PDF，松手即自动识别…",
                    text: $quickTextDraft,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(NetlasTheme.TypeScale.body)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(3...5)
                .focused($isComposerFocused)
                .padding(.horizontal, NetlasTheme.Space.s12)
                .padding(.top, NetlasTheme.Space.s12)
                .padding(.bottom, NetlasTheme.Space.s8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                Divider().opacity(0.32)

                HStack(spacing: NetlasTheme.Space.s6) {
                    roleMenuPill(compact: true)

                    Spacer(minLength: NetlasTheme.Space.s4)

                    Button {
                        store.ingestPasteboardWithAI(lockingProjectID: controller.lockedProjectID)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 11, weight: .medium))
                            Text("粘贴")
                                .font(NetlasTheme.TypeScale.caption)
                        }
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .capsule, horizontalPadding: 8, verticalPadding: 4))
                    .help("粘贴剪贴板中的截图、文件或文本 (⌥⌘V)")

                    Button {
                        pickFilesForIngestion()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "paperclip")
                                .font(.system(size: 11, weight: .medium))
                            Text("文件")
                                .font(NetlasTheme.TypeScale.caption)
                        }
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .capsule, horizontalPadding: 8, verticalPadding: 4))
                    .help("选择 PDF、Excel、Word、发票或截图")

                    if hasDraftText {
                        Button {
                            submitQuickText()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("立即识别")
                                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                                Text("⌘↩")
                                    .font(NetlasTheme.TypeScale.captionCompact)
                                    .opacity(0.75)
                            }
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .accent, shape: .capsule, horizontalPadding: 10, verticalPadding: 4))
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, 6)
            }
            .background(
                NetlasTheme.Surface.input.opacity(colorScheme == .dark ? 0.68 : 0.86),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isComposerFocused ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle,
                        lineWidth: isComposerFocused ? 1.25 : 0.75
                    )
            }
            .padding(.horizontal, NetlasTheme.Space.s16)

            HStack(spacing: 6) {
                Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "hand.draw")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : NetlasTheme.Text.tertiary)
                Text(
                    isDropTargeted
                        ? "松手即自动展开并识别拖入内容"
                        : "始终浮于 Finder、微信与 ERP 之上 · 直接拖放任意内容即刻识别"
                )
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(isDropTargeted ? Color.accentColor : NetlasTheme.Text.tertiary)
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, NetlasTheme.Space.s20)
            .padding(.vertical, 10)
        }
    }

    private var compactStatusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(activeStatusTone.foreground)
                .frame(width: 6, height: 6)
            Text(activeStatusShortLabel)
                .font(NetlasTheme.TypeScale.captionCompact)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(NetlasTheme.Control.fill, in: Capsule())
        .overlay {
            Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
        .help("当前活动端点与隐私策略：\(activePrivacyMode.label)")
    }

    // MARK: - Expanded Review Workbench Mode

    private var expandedWorkbenchBody: some View {
        VStack(spacing: 0) {
            expandedHeaderBar
            Divider().opacity(0.45)

            if controller.isProcessing || !controller.sourceItems.isEmpty || controller.statusBanner != nil {
                progressAndStatusBar
                Divider().opacity(0.4)
            }

            HStack(spacing: 0) {
                leftSourceAndPreviewColumn
                    .frame(width: 300)

                Divider().opacity(0.45)

                rightProposalsColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.45)
            bottomCommitBar
        }
    }

    private var expandedHeaderBar: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("AI 助手")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.primary)
            }

            if let lockedID = controller.lockedProjectID,
               let lockedProject = store.project(with: lockedID) {
                lockedCasePill(lockedProject, maxWidth: 160)
            }

            Spacer(minLength: NetlasTheme.Space.s8)

            roleMenuPill(compact: false)
            activeEndpointPrivacyPill

            Button {
                store.ingestPasteboardWithAI(lockingProjectID: controller.lockedProjectID)
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .circle, horizontalPadding: 6, verticalPadding: 6))
            .help("粘贴剪贴板截图、文件或文本 (⌥⌘V)")

            Button {
                pickFilesForIngestion()
            } label: {
                Image(systemName: "doc.badge.plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .circle, horizontalPadding: 6, verticalPadding: 6))
            .help("添加文件识别…")

            settingsGearButton

            Button {
                controller.resetAll()
                selectedSourceItemID = nil
                activeGrounding = nil
                commitErrorMessage = nil
            } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 6, verticalPadding: 6))
            .help("清空队列并收起为紧凑浮窗")

            closeCircleButton
        }
        .padding(.horizontal, NetlasTheme.Space.s16)
        .padding(.vertical, NetlasTheme.Space.s12)
        .background(NetlasTheme.Surface.headerBar.opacity(0.62))
    }

    private func lockedCasePill(_ lockedProject: Project, maxWidth: CGFloat) -> some View {
        HStack(spacing: NetlasTheme.Space.s4) {
            Circle()
                .fill(lockedProject.displayColor)
                .frame(width: 7, height: 7)
            Text(lockedProject.name)
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: maxWidth)
            Button {
                controller.lockedProjectID = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain)
            .help("解除归属案件锁定")
        }
        .foregroundStyle(lockedProject.displayColor)
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, 3)
        .background(lockedProject.displayColor.opacity(0.14), in: Capsule())
        .overlay {
            Capsule().strokeBorder(lockedProject.displayColor.opacity(0.34), lineWidth: 0.75)
        }
    }

    private func roleMenuPill(compact: Bool) -> some View {
        Menu {
            Button {
                profileStore.autoRouteRoles = true
            } label: {
                if profileStore.autoRouteRoles {
                    Label("自动匹配专职 AI 角色", systemImage: "checkmark")
                } else {
                    Text("自动匹配专职 AI 角色")
                }
            }
            Divider()
            ForEach(profileStore.roleProfiles.filter(\.isEnabled)) { role in
                let isPicked = !profileStore.autoRouteRoles && profileStore.selectedRoleID == role.id
                Button {
                    profileStore.autoRouteRoles = false
                    profileStore.selectedRoleID = role.id
                } label: {
                    if isPicked {
                        Label("\(role.name)（\(role.roleTitle)）", systemImage: "checkmark")
                    } else {
                        Text("\(role.name)（\(role.roleTitle)）")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "person.badge.key.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text(profileStore.autoRouteRoles ? (compact ? "自动路由" : "自动路由角色") : profileStore.selectedRoleProfile.name)
                    .font(NetlasTheme.TypeScale.caption.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(NetlasTheme.Text.secondary)
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, 4)
            .background(NetlasTheme.Control.fill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("选择按文档类型自动匹配角色，或指定单一 AI 角色")
    }

    private var settingsGearButton: some View {
        Button {
            openAISettings()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(NetlasTheme.Text.secondary)
        }
        .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 6, verticalPadding: 6))
        .help("AI 端点与角色设置")
    }

    private var closeCircleButton: some View {
        Button {
            closeWorkbench()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NetlasTheme.Text.secondary)
        }
        .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 6, verticalPadding: 6))
        .help("关闭 AI 助手 (Esc)")
    }

    private var activeEndpointPrivacyPill: some View {
        let ep = profileStore.activeEndpoint
        let mode = activePrivacyMode
        let label = controller.useOfflineHeuristicOnly
            ? "纯本地规则"
            : "\(ep?.name ?? "未配置") · \(mode.shortBadge)"

        return NetlasPill(
            text: label,
            style: .tone(activeStatusTone),
            size: .regular,
            systemImage: mode == .localOffline ? "lock.shield.fill" : "shield.lefthalf.filled"
        )
        .help("当前活动端点与隐私策略：\(mode.label)")
    }

    private var progressAndStatusBar: some View {
        let parsingCount = controller.sourceItems.filter { $0.state == .parsingLocal || $0.state == .queued }.count
        let duplicateCount = controller.sourceItems.filter {
            if case .skippedDuplicate = $0.state { return true }
            return false
        }.count
        let extractingCount = controller.sourceItems.filter {
            if case .extractingAI = $0.state { return true }
            return false
        }.count
        let completedCount = controller.sourceItems.filter {
            if case .completed = $0.state { return true }
            return false
        }.count
        let usage = controller.totalTokenUsage
        let hasOfflineFallback = controller.sourceItems.contains(where: \.usedOfflineFallback)

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            HStack(spacing: NetlasTheme.Space.s12) {
                if controller.isProcessing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                }

                stageStatChip(label: "本地解析", count: parsingCount, active: parsingCount > 0)
                stageStatChip(label: "跳过重复", count: duplicateCount, active: duplicateCount > 0)
                stageStatChip(label: "AI 识别中", count: extractingCount, active: extractingCount > 0)
                stageStatChip(label: "已完成", count: completedCount, active: completedCount > 0)

                Spacer(minLength: NetlasTheme.Space.s8)

                if usage.totalTokens > 0 || usage.latencyMillis > 0 {
                    Text("Token \(usage.inputTokens)/\(usage.outputTokens) · \(usage.latencyMillis)ms")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .netlasNumeric()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }

                Toggle(
                    "纯离线规则",
                    isOn: Binding(
                        get: { controller.useOfflineHeuristicOnly },
                        set: { controller.useOfflineHeuristicOnly = $0 }
                    )
                )
                .font(NetlasTheme.TypeScale.caption)
                .toggleStyle(.checkbox)
                .help("开启后不调用任何远程或本地 LLM，仅用内置中文法律/财务规则引擎解析")
            }

            if let banner = controller.statusBanner.trimmedNonEmpty {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: hasOfflineFallback ? "bolt.shield.fill" : "info.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.info.foreground)
                    Text(banner)
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(2)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s16)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(NetlasTheme.Surface.surfaceSubtle.opacity(0.6))
    }

    private func stageStatChip(label: String, count: Int, active: Bool) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(active ? NetlasTheme.Text.primary : NetlasTheme.Text.tertiary)
            Text("\(count)")
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .netlasNumeric()
                .foregroundStyle(active ? Color.accentColor : NetlasTheme.Text.tertiary)
        }
    }

    private var leftSourceAndPreviewColumn: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                HStack {
                    Text("来源队列（\(controller.sourceItems.count)）")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .netlasNumeric()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    Spacer()
                    Text("可随时继续拖入")
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                }
                .padding(.horizontal, NetlasTheme.Space.s12)
                .padding(.top, NetlasTheme.Space.s8)

                ScrollView {
                    LazyVStack(spacing: NetlasTheme.Space.s6) {
                        ForEach(controller.sourceItems) { item in
                            sourceItemRow(item)
                        }
                    }
                    .padding(.horizontal, NetlasTheme.Space.s12)
                    .padding(.bottom, NetlasTheme.Space.s8)
                }
            }
            .frame(minHeight: 160, maxHeight: 240)

            Divider().opacity(0.45)

            sourcePreviewInspector
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(NetlasTheme.Surface.surfaceSubtle.opacity(0.42))
    }

    private func sourceItemRow(_ item: AIIngestionSourceItem) -> some View {
        let isSelected = selectedSourceItem?.id == item.id
        let roleName = item.assignedRoleID.flatMap { rid in
            profileStore.roleProfiles.first(where: { $0.id == rid })?.name
        }

        return HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
            sourceStateIcon(item.state)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayName)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(item.state.statusLabel)
                    .font(NetlasTheme.TypeScale.captionCompactRegular)
                    .foregroundStyle(sourceStateColor(item.state))
                    .lineLimit(2)

                HStack(spacing: NetlasTheme.Space.s4) {
                    if let roleName {
                        NetlasPill(text: roleName, style: .subtle, size: .compact)
                    }
                    if item.usedOfflineFallback {
                        NetlasPill(text: "离线规则", style: .tone(NetlasTheme.Semantic.info), size: .compact)
                    }
                }
            }

            Spacer(minLength: 2)

            VStack(spacing: 4) {
                if case .failed = item.state {
                    Button {
                        let roleID = item.assignedRoleID ?? profileStore.selectedRoleProfile.id
                        Task { await controller.rerunSourceItem(item.id, withRoleID: roleID) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                    .help("重试识别")
                }

                Menu {
                    ForEach(profileStore.roleProfiles) { role in
                        Button("用「\(role.name)」重新识别") {
                            Task { await controller.rerunSourceItem(item.id, withRoleID: role.id) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .frame(width: 20, height: 20)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("指定其他 AI 角色重新识别该文书")
            }
        }
        .padding(NetlasTheme.Space.s8)
        .background(
            isSelected ? Color.accentColor.opacity(0.11) : NetlasTheme.Surface.surface.opacity(0.85),
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(
                    isSelected ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                    lineWidth: isSelected ? 1 : 0.75
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous))
        .onTapGesture {
            selectedSourceItemID = item.id
        }
    }

    @ViewBuilder
    private func sourceStateIcon(_ state: AIIngestionItemState) -> some View {
        switch state {
        case .queued:
            Image(systemName: "clock")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(NetlasTheme.Text.tertiary)
        case .parsingLocal, .extractingAI:
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.65)
                .frame(width: 14, height: 14)
        case .skippedDuplicate:
            Image(systemName: "doc.on.doc.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NetlasTheme.Semantic.success.foreground)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
        }
    }

    private func sourceStateColor(_ state: AIIngestionItemState) -> Color {
        switch state {
        case .failed: return NetlasTheme.Semantic.overdue.foreground
        case .skippedDuplicate: return NetlasTheme.Semantic.warning.foreground
        case .completed: return NetlasTheme.Semantic.success.foreground
        default: return NetlasTheme.Text.secondary
        }
    }

    private var sourcePreviewInspector: some View {
        let item = selectedSourceItem
        let pages = item?.prepared?.pages ?? []
        let totalPages = max(1, pages.count)
        let clampedPage = min(max(1, previewPageNumber), totalPages)
        let currentPageObj = pages.first(where: { $0.pageNumber == clampedPage }) ?? pages.first
        let imageData: Data? = item?.prepared?.previewJPEGDataByPage[clampedPage]
            ?? item?.prepared?.previewJPEGDataByPage[1]
            ?? item?.pastedImagePNGData
        let highlightMatchesItem = activeGrounding == nil
            || activeGrounding?.sourceFileID == nil
            || activeGrounding?.sourceFileID == item?.id
        let activeBox = highlightMatchesItem ? activeGrounding?.boundingBox : nil
        let activeQuote = highlightMatchesItem ? activeGrounding?.quote.trimmedNonEmpty : nil

        return VStack(spacing: 0) {
            HStack(spacing: NetlasTheme.Space.s6) {
                Text("原件对照预览")
                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)

                Spacer()

                if totalPages > 1 {
                    HStack(spacing: 4) {
                        Button {
                            previewPageNumber = max(1, clampedPage - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                        .disabled(clampedPage <= 1)

                        Text("\(clampedPage)/\(totalPages)")
                            .font(NetlasTheme.TypeScale.captionCompact)
                            .netlasNumeric()
                            .foregroundStyle(NetlasTheme.Text.secondary)

                        Button {
                            previewPageNumber = min(totalPages, clampedPage + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                        .disabled(clampedPage >= totalPages)
                    }
                }

                if imageData != nil {
                    CapsuleSegmentedPicker(
                        items: PreviewTab.allCases.map { .init(value: $0, title: $0.title) },
                        selection: $previewTab
                    )
                    .padding(2)
                    .background(NetlasTheme.Control.fill, in: Capsule())
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s12)
            .padding(.vertical, NetlasTheme.Space.s6)

            if let activeQuote {
                HStack(spacing: 4) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                    Text("高亮依据：\(activeQuote)")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                    Button {
                        activeGrounding = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(NetlasTheme.Text.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, 4)
                .background(NetlasTheme.Semantic.warning.background)
            }

            if let item {
                if previewTab == .image, let imageData, let nsImage = NSImage(data: imageData) {
                    groundedImageView(nsImage: nsImage, boundingBox: activeBox)
                        .padding(NetlasTheme.Space.s8)
                } else {
                    let rawText = currentPageObj?.reconstructedText.trimmedNonEmpty
                        ?? item.pastedRawText.trimmedNonEmpty
                        ?? "本地解析中或该页无文本内容。"
                    ScrollView {
                        Text(highlightedAttributedText(rawText, quote: activeQuote))
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(NetlasTheme.Space.s12)
                    }
                }
            } else {
                VStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "doc.viewfinder")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                    Text("选中来源文书后可在此对照原图与提取文本")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(NetlasTheme.Space.s16)
            }
        }
    }

    private func groundedImageView(nsImage: NSImage, boundingBox: CGRectCodable?) -> some View {
        GeometryReader { proxy in
            let containerSize = proxy.size
            let imgSize = nsImage.size
            let fitRect = aspectFitRect(imageSize: imgSize, in: containerSize)

            ZStack(alignment: .topLeading) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: containerSize.width, height: containerSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous))

                if let box = boundingBox, box.width > 0, box.height > 0 {
                    let x = fitRect.minX + CGFloat(box.x) * fitRect.width
                    let y = fitRect.minY + CGFloat(box.y) * fitRect.height
                    let w = CGFloat(box.width) * fitRect.width
                    let h = CGFloat(box.height) * fitRect.height

                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(NetlasTheme.Semantic.warning.foreground.opacity(0.22))
                        .overlay {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(NetlasTheme.Semantic.warning.foreground, lineWidth: 1.5)
                        }
                        .frame(width: max(8, w), height: max(8, h))
                        .offset(x: x, y: y)
                }
            }
        }
    }

    private func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - w) * 0.5,
            y: (containerSize.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    private func highlightedAttributedText(_ fullText: String, quote: String?) -> AttributedString {
        var attributed = AttributedString(fullText)
        guard let quote, !quote.isEmpty else { return attributed }
        if let range = attributed.range(of: quote, options: .caseInsensitive) {
            attributed[range].backgroundColor = NetlasTheme.Semantic.warning.foreground.opacity(0.28)
            attributed[range].foregroundColor = NetlasTheme.Text.primary
        }
        return attributed
    }

    private var rightProposalsColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: NetlasTheme.Space.s8) {
                Text("待审核入库提案（\(controller.proposals.count)）")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .netlasNumeric()
                    .foregroundStyle(NetlasTheme.Text.primary)

                Spacer()

                if !controller.proposals.isEmpty {
                    CapsuleSegmentedPicker(
                        items: ProposalListMode.allCases.map { .init(value: $0, title: $0.title) },
                        selection: $listMode
                    )
                    .padding(2)
                    .background(NetlasTheme.Control.fill, in: Capsule())

                    Button("全选") {
                        for idx in controller.proposals.indices {
                            controller.proposals[idx].isSelected = true
                        }
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(NetlasTheme.Radius.sm)))
                    .font(NetlasTheme.TypeScale.caption)

                    Button("全不选") {
                        for idx in controller.proposals.indices {
                            controller.proposals[idx].isSelected = false
                        }
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(NetlasTheme.Radius.sm)))
                    .font(NetlasTheme.TypeScale.caption)
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s16)
            .padding(.vertical, NetlasTheme.Space.s8)
            .background(NetlasTheme.Surface.headerBar.opacity(0.45))

            Divider().opacity(0.4)

            if controller.proposals.isEmpty {
                waitingForProposalsState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: NetlasTheme.Space.s12) {
                        if listMode == .clustered {
                            ForEach(controller.proposalClusters) { cluster in
                                clusterSection(cluster)
                            }
                        } else {
                            ForEach(controller.proposals.map(\.id), id: \.self) { proposalID in
                                if let binding = bindingForProposal(id: proposalID) {
                                    AIWorkbenchProposalCard(
                                        store: store,
                                        controller: controller,
                                        proposal: binding,
                                        onHighlightGrounding: applyGroundingHighlight
                                    )
                                }
                            }
                        }
                    }
                    .padding(NetlasTheme.Space.s16)
                }
            }
        }
    }

    private func clusterSection(_ cluster: AIProposalCluster) -> some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
            HStack(spacing: NetlasTheme.Space.s6) {
                switch cluster.kind {
                case .needsDisambiguation:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                case .existingCase(let pid, _, _):
                    if let proj = store.project(with: pid) {
                        NetlasCaseMonogramBadge(name: proj.name, color: proj.displayColor, size: .mini)
                    } else {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                case .newCase:
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.info.foreground)
                case .draftOnly:
                    Image(systemName: "doc.plaintext.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }

                Text(cluster.title)
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)

                NetlasPill(text: "\(cluster.proposalIDs.count) 项", style: .subtle, size: .compact, numeric: true)
                Spacer()
            }
            .padding(.top, 2)

            ForEach(cluster.proposalIDs, id: \.self) { proposalID in
                if let binding = bindingForProposal(id: proposalID) {
                    AIWorkbenchProposalCard(
                        store: store,
                        controller: controller,
                        proposal: binding,
                        onHighlightGrounding: applyGroundingHighlight
                    )
                }
            }
        }
    }

    private var waitingForProposalsState: some View {
        VStack(spacing: NetlasTheme.Space.s12) {
            if controller.isProcessing {
                ProgressView()
                    .controlSize(.regular)
                Text("正在本地解析并执行 AI 结构化提取…")
                    .font(NetlasTheme.TypeScale.bodyMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
            } else {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                Text("暂无待审核入库提案")
                    .font(NetlasTheme.TypeScale.bodyMedium)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Text("继续向窗口任意位置拖入文本、截图或文档，松手即刻自动识别。")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(NetlasTheme.Space.s24)
    }

    private var bottomCommitBar: some View {
        let selectedCount = selectedProposals.count
        let canCommit = selectedCount > 0 && blockerSummaryText == nil && !controller.isProcessing

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            if let err = commitErrorMessage {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                    Text(err)
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                    Spacer()
                    Button("知道了") { commitErrorMessage = nil }
                        .buttonStyle(.plain)
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                }
                .padding(.horizontal, NetlasTheme.Space.s16)
                .padding(.top, NetlasTheme.Space.s6)
            } else if let report = controller.lastCommitReport {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                    Text(report.summaryMessage)
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                    Spacer()
                }
                .padding(.horizontal, NetlasTheme.Space.s16)
                .padding(.top, NetlasTheme.Space.s6)
            }

            HStack(spacing: NetlasTheme.Space.s8) {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Text("双署名审计")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .foregroundStyle(NetlasTheme.Text.tertiary)

                    OperatorAvatarBadge(identity: store.operatorStore.currentOperator, size: 20)

                    Text(store.operatorStore.currentOperator.displayName)
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(NetlasTheme.Text.primary)

                    Text("×")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Text.tertiary)

                    DelegatedAIActorBadge(delegated: previewDelegatedActor, compact: false)
                }

                Spacer(minLength: NetlasTheme.Space.s8)

                if let blocker = blockerSummaryText {
                    NetlasPill(
                        text: blocker,
                        style: .tone(NetlasTheme.Semantic.overdue),
                        size: .regular,
                        systemImage: "exclamationmark.triangle.fill"
                    )
                }

                Button("清空已完成") {
                    controller.clearCompleted()
                    commitErrorMessage = nil
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(NetlasTheme.Radius.md)))
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .disabled(!controller.sourceItems.contains { $0.state.isFinished })

                Button {
                    performCommit()
                } label: {
                    Text("确认入库（\(selectedCount) 项）")
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .netlasNumeric()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canCommit)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, NetlasTheme.Space.s16)
            .padding(.vertical, NetlasTheme.Space.s12)
        }
        .background(NetlasTheme.Surface.headerBar.opacity(0.65))
    }

    // MARK: - Actions

    private func submitQuickText() {
        let draft = quickTextDraft
        if store.ingestDirectText(draft, lockingProjectID: controller.lockedProjectID) {
            quickTextDraft = ""
        }
    }

    private func openAISettings() {
        store.workspaceSettingsTab = 4
        store.showWorkspaceSettings = true
        NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible })?.makeKeyAndOrderFront(nil)
    }

    private func closeWorkbench() {
        if let onRequestClose {
            onRequestClose()
        } else {
            dismiss()
        }
    }

    private func bindingForProposal(id: UUID) -> Binding<AIExtractionProposal>? {
        guard controller.proposals.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: {
                controller.proposals.first(where: { $0.id == id })
                    ?? AIExtractionProposal(sourceDisplayTitle: "")
            },
            set: { updated in
                if let idx = controller.proposals.firstIndex(where: { $0.id == id }) {
                    controller.proposals[idx] = updated
                }
            }
        )
    }

    private func applyGroundingHighlight(_ span: AIGroundedSpan) {
        activeGrounding = span
        if let sid = span.sourceFileID,
           controller.sourceItems.contains(where: { $0.id == sid }) {
            selectedSourceItemID = sid
        }
        if let pageRef = span.pageOrRegionRef.trimmedNonEmpty,
           let parsedPage = extractPageNumber(from: pageRef) {
            previewPageNumber = parsedPage
        }
        if span.boundingBox != nil {
            previewTab = .image
        } else if span.quote.trimmedNonEmpty != nil {
            previewTab = .text
        }
    }

    private func extractPageNumber(from ref: String) -> Int? {
        let digits = ref.filter(\.isNumber)
        guard let num = Int(digits), num > 0 else { return nil }
        return num
    }

    private func pickFilesForIngestion() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "开始识别"
        panel.message = "选择 PDF、Excel (.xlsx)、Word (.docx)、截图图片或文本文件"
        var allowed: [UTType] = [.pdf, .png, .jpeg, .tiff, .heic, .plainText, .commaSeparatedText]
        if let xlsx = UTType(filenameExtension: "xlsx") { allowed.append(xlsx) }
        if let docx = UTType(filenameExtension: "docx") { allowed.append(docx) }
        if let md = UTType(filenameExtension: "md") { allowed.append(md) }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        let locked = controller.lockedProjectID
        Task { @MainActor in
            await controller.ingestFiles(urls: urls, lockedProjectID: locked)
        }
    }

    private func performCommit() {
        commitErrorMessage = nil
        switch controller.commitApprovedProposals() {
        case .success(let report):
            if controller.proposals.isEmpty && report.noticeDrafts.isEmpty {
                closeWorkbench()
            }
        case .failure(let error):
            commitErrorMessage = error.localizedDescription
        }
    }
}
