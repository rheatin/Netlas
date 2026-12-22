import AppKit
import SwiftUI

/// AI 智能识别工作台中的单条提案审核与 5 类交互式消歧卡片。
struct AIWorkbenchProposalCard: View {
    let store: AppStore
    let controller: AIIngestionController
    @Binding var proposal: AIExtractionProposal
    let onHighlightGrounding: (AIGroundedSpan) -> Void

    @State private var showOtherCasePicker = false
    @State private var copiedNoticeDraft = false
    @State private var activePartyPickerID: UUID?

    private static let ymdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let ymdTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private var assignedRole: AIRoleProfile {
        store.aiProfileStore.roleProfiles.first(where: { $0.id == proposal.assignedRoleID })
            ?? store.aiProfileStore.selectedRoleProfile
    }

    private var targetExistingProject: Project? {
        guard case .existingCase(let pid) = proposal.targetChoice else { return nil }
        return store.project(with: pid)
    }

    private var targetProjectNodes: [Node] {
        guard let pid = targetExistingProject?.id else { return [] }
        return store.nodes(in: pid)
    }

    private var showsNodeSection: Bool {
        switch proposal.selectedIntent {
        case .createOrUpdateCaseAndNodes, .createPaymentTodoNode, .rescheduleExistingNode, .appendProceedingStage:
            return !proposal.proposedNodes.isEmpty
        case .recordFulfilledVoucher, .attachArchiveOnly, .draftNoticeOnly:
            return false
        }
    }

    private var showsVoucherSection: Bool {
        !proposal.proposedVouchers.isEmpty
            && (proposal.selectedIntent == .recordFulfilledVoucher
                || proposal.selectedIntent == .createOrUpdateCaseAndNodes)
    }

    private var cardBorderColor: Color {
        if proposal.isSelected && proposal.hasMissingStatutoryAnchor {
            return NetlasTheme.Semantic.overdue.border
        }
        if proposal.isSelected && proposal.hasUnresolvedDisambiguation {
            return NetlasTheme.Semantic.warning.border
        }
        return NetlasTheme.Stroke.subtle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s12) {
            headerSection

            if let dupWarning = proposal.duplicateAuditWarning.trimmedNonEmpty {
                duplicateWarningBanner(dupWarning)
            }

            // Class 1: Intent Disambiguation
            if !proposal.intentOptions.isEmpty {
                intentDisambiguationSection
            }

            // Class 2: Case & Party Attribution (skipped when draftNoticeOnly)
            if proposal.selectedIntent != .draftNoticeOnly {
                caseAttributionSection
                if !proposal.parties.isEmpty {
                    partiesResolutionSection
                }
            }

            // Class 3 & Class 4: Nodes, Mutation Strategy & Statutory Anchors
            if showsNodeSection {
                nodesDisambiguationSection
            }

            // Class 5: Cross-Doc Field Conflicts
            if !proposal.fieldConflicts.isEmpty {
                fieldConflictsSection
            }

            // Financial Vouchers
            if showsVoucherSection {
                vouchersSection
            }

            // Copyable Notice Draft
            if let draft = proposal.noticeDraft {
                noticeDraftSection(draft)
            }
        }
        .padding(NetlasTheme.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surface,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: proposal.hasMissingStatutoryAnchor || proposal.hasUnresolvedDisambiguation ? 1.25 : 0.75)
        }
        .opacity(proposal.isSelected ? 1.0 : 0.65)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: NetlasTheme.Space.s8) {
            Toggle("", isOn: $proposal.isSelected)
                .labelsHidden()
                .toggleStyle(.checkbox)

            Image(systemName: proposal.documentKind.systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text(proposal.sourceDisplayTitle)
                .font(NetlasTheme.TypeScale.bodySemibold)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            NetlasPill(text: proposal.documentKind.label, style: .subtle, size: .compact)

            NetlasPill(
                text: assignedRole.name,
                style: .tinted(operatorAvatarColor(hex: assignedRole.avatarColorHex)),
                size: .compact,
                systemImage: "sparkles"
            )

            Spacer(minLength: NetlasTheme.Space.s4)

            if proposal.hasMissingStatutoryAnchor {
                NetlasPill(
                    text: "缺法定基准日",
                    style: .solidTone(NetlasTheme.Semantic.overdue),
                    size: .compact,
                    systemImage: "exclamationmark.shield.fill"
                )
            } else if proposal.hasUnresolvedDisambiguation {
                NetlasPill(
                    text: "待确认消歧",
                    style: .tone(NetlasTheme.Semantic.warning),
                    size: .compact,
                    systemImage: "questionmark.circle.fill"
                )
            } else {
                NetlasPill(
                    text: proposal.confidence.label,
                    style: .tone(confidenceTone(proposal.confidence)),
                    size: .compact
                )
            }

            if let grounding = proposal.proposedProject?.grounding,
               grounding.quote.trimmedNonEmpty != nil || grounding.boundingBox != nil {
                Button {
                    onHighlightGrounding(grounding)
                } label: {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 5, verticalPadding: 5))
                .help("在左侧原件预览中定位依据")
            }
        }
    }

    private func duplicateWarningBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                .padding(.top, 1)
            Text(message)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(NetlasTheme.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Semantic.warning.background,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(NetlasTheme.Semantic.warning.border, lineWidth: 0.75)
        }
    }

    // MARK: - Class 1: Intent Pills

    private var intentDisambiguationSection: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            sectionLabel("1 · 入库意图", systemImage: "arrow.triangle.branch")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: NetlasTheme.Space.s6) {
                    ForEach(proposal.intentOptions) { option in
                        let isActive = proposal.selectedIntent == option.id
                        Button {
                            controller.selectIntent(option.id, for: proposal.id)
                        } label: {
                            HStack(spacing: NetlasTheme.Space.s4) {
                                Image(systemName: isActive ? "largecircle.fill.circle" : "circle")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(option.title)
                                    .font(NetlasTheme.TypeScale.caption.weight(isActive ? .semibold : .medium))
                                if option.isRecommended {
                                    Text("推荐")
                                        .font(NetlasTheme.TypeScale.captionCompact)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(
                                            isActive ? Color.white.opacity(0.22) : Color.accentColor.opacity(0.14),
                                            in: Capsule()
                                        )
                                }
                            }
                            .foregroundStyle(isActive ? Color.white : NetlasTheme.Text.primary)
                            .padding(.horizontal, NetlasTheme.Space.s8)
                            .padding(.vertical, 5)
                            .background(
                                isActive ? Color.accentColor : NetlasTheme.Control.fill,
                                in: Capsule()
                            )
                            .overlay {
                                Capsule().strokeBorder(
                                    isActive ? Color.clear : NetlasTheme.Stroke.subtle,
                                    lineWidth: 0.75
                                )
                            }
                        }
                        .buttonStyle(.plain)
                        .help(option.subtitle)
                    }
                }
            }

            if let selectedOpt = proposal.intentOptions.first(where: { $0.id == proposal.selectedIntent }),
               let subtitle = selectedOpt.subtitle.trimmedNonEmpty {
                Text(subtitle)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
        }
    }

    // MARK: - Class 2: Case Attribution & New Case Fields

    private var caseAttributionSection: some View {
        let projectItems: [SearchablePickerItem<UUID>] = store.data.projects
            .sorted { lhs, rhs in
                if lhs.isArchived != rhs.isArchived { return !lhs.isArchived }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            .map { proj in
                SearchablePickerItem(
                    id: proj.id,
                    title: proj.name,
                    subtitle: [proj.effectiveCaseNumber, proj.effectiveCourt].compactMap(\.trimmedNonEmpty).joined(separator: " · ").trimmedNonEmpty,
                    trailingText: proj.isArchived ? "已归档" : nil,
                    sectionTitle: proj.isArchived ? "已归档案件" : "在办案件",
                    badgeColor: proj.displayColor,
                    searchTokens: [proj.archiveNumber, proj.effectiveCaseNumber, proj.effectiveCourt, proj.businessProject].compactMap(\.trimmedNonEmpty)
                )
            }

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            HStack {
                sectionLabel("2 · 归属案件", systemImage: "folder.fill")
                Spacer()
                if proposal.targetChoice == .needsUserSelection {
                    NetlasPill(
                        text: "请选择归属案件",
                        style: .tone(NetlasTheme.Semantic.warning),
                        size: .compact
                    )
                }
            }

            VStack(spacing: NetlasTheme.Space.s4) {
                ForEach(proposal.caseCandidates.prefix(4)) { candidate in
                    let isChosen = proposal.targetChoice == .existingCase(candidate.id)
                    caseCandidateRow(candidate: candidate, isChosen: isChosen)
                }

                // Selected existing case not in top candidates
                if case .existingCase(let pid) = proposal.targetChoice,
                   !proposal.caseCandidates.prefix(4).contains(where: { $0.id == pid }),
                   let chosenProject = store.project(with: pid) {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        Image(systemName: "largecircle.fill.circle")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        NetlasCaseMonogramBadge(name: chosenProject.name, color: chosenProject.displayColor, size: .mini)
                        Text(chosenProject.name)
                            .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        if let cn = chosenProject.effectiveCaseNumber?.trimmedNonEmpty {
                            Text(cn)
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                        }
                        Spacer()
                        NetlasPill(text: "已手动指定", style: .tone(NetlasTheme.Semantic.info), size: .compact)
                    }
                    .padding(.horizontal, NetlasTheme.Space.s8)
                    .padding(.vertical, NetlasTheme.Space.s6)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                            .strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 1)
                    }
                }

                HStack(spacing: NetlasTheme.Space.s8) {
                    // Pick any other existing case via SearchablePickerPopover
                    Button {
                        showOtherCasePicker = true
                    } label: {
                        HStack(spacing: NetlasTheme.Space.s4) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10, weight: .semibold))
                            Text("选择其他既有案件…")
                                .font(NetlasTheme.TypeScale.caption.weight(.medium))
                        }
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(NetlasTheme.Radius.sm)))
                    .popover(isPresented: $showOtherCasePicker, arrowEdge: .bottom) {
                        SearchablePickerPopover(
                            items: projectItems,
                            selectedID: targetExistingProject?.id,
                            searchPlaceholder: "搜索案件名、案号、档案号或法院…",
                            emptyText: "未找到匹配的既有案件",
                            width: 320,
                            maxListHeight: 300,
                            onSelect: { pid in
                                controller.selectTargetCase(.existingCase(pid), for: proposal.id)
                                showOtherCasePicker = false
                            },
                            onDismiss: { showOtherCasePicker = false }
                        )
                    }

                    // Create new standalone case option
                    let isNewCase = proposal.targetChoice == .createNewCase
                    Button {
                        controller.selectTargetCase(.createNewCase, for: proposal.id)
                    } label: {
                        HStack(spacing: NetlasTheme.Space.s4) {
                            Image(systemName: isNewCase ? "largecircle.fill.circle" : "plus.circle")
                                .font(.system(size: 11, weight: .semibold))
                            Text("新建独立案件")
                                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        }
                        .foregroundStyle(isNewCase ? Color.accentColor : NetlasTheme.Text.primary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(
                        role: isNewCase ? .accent : .subtle,
                        shape: .roundedRect(NetlasTheme.Radius.sm)
                    ))

                    Spacer()
                }
                .padding(.top, 2)

                if proposal.targetChoice == .createNewCase {
                    newCaseEditorBox
                }
            }
        }
    }

    private func caseCandidateRow(candidate: AICaseMatchCandidate, isChosen: Bool) -> some View {
        Button {
            controller.selectTargetCase(.existingCase(candidate.id), for: proposal.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isChosen ? Color.accentColor : NetlasTheme.Text.tertiary)

                    Text(candidate.projectName)
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)

                    if let cn = candidate.caseNumber.trimmedNonEmpty {
                        Text(cn)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .lineLimit(1)
                    }

                    if let role = candidate.partyRole {
                        NetlasPill(text: role.label, style: .tone(role.netlasTone), size: .compact)
                    }

                    Spacer(minLength: 4)

                    Text("匹配 \(candidate.score) 分")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .netlasNumeric()
                        .foregroundStyle(isChosen ? Color.accentColor : NetlasTheme.Text.tertiary)
                }

                if !candidate.matchReasons.isEmpty || candidate.recentAuditHint.trimmedNonEmpty != nil {
                    HStack(spacing: NetlasTheme.Space.s4) {
                        ForEach(candidate.matchReasons.prefix(4), id: \.self) { reason in
                            NetlasPill(text: reason, style: .subtle, size: .compact)
                        }
                        if let hint = candidate.recentAuditHint.trimmedNonEmpty {
                            Text(hint)
                                .font(NetlasTheme.TypeScale.captionCompactRegular)
                                .foregroundStyle(NetlasTheme.Text.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 18)
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isChosen ? Color.accentColor.opacity(0.10) : NetlasTheme.Surface.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    .strokeBorder(
                        isChosen ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                        lineWidth: isChosen ? 1 : 0.75
                    )
            }
        }
        .buttonStyle(.plain)
    }

    private var newCaseEditorBox: some View {
        let projectFieldsBinding = Binding<AIProposedProjectFields>(
            get: { proposal.proposedProject ?? AIProposedProjectFields(name: proposal.sourceDisplayTitle) },
            set: { proposal.proposedProject = $0 }
        )

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            HStack(spacing: NetlasTheme.Space.s8) {
                TextField("新案件名称（必填）", text: projectFieldsBinding.name)
                    .textFieldStyle(.roundedBorder)
                    .font(NetlasTheme.TypeScale.bodySmall)

                TextField(
                    "案号（可选）",
                    text: Binding(
                        get: { projectFieldsBinding.wrappedValue.caseNumber ?? "" },
                        set: { projectFieldsBinding.wrappedValue.caseNumber = $0.trimmedNonEmpty }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(NetlasTheme.TypeScale.bodySmall)
                .frame(maxWidth: 210)
            }

            HStack(spacing: NetlasTheme.Space.s8) {
                TextField(
                    "法院/仲裁机构（可选）",
                    text: Binding(
                        get: { projectFieldsBinding.wrappedValue.court ?? "" },
                        set: { projectFieldsBinding.wrappedValue.court = $0.trimmedNonEmpty }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(NetlasTheme.TypeScale.bodySmall)

                TextField(
                    "案由（可选）",
                    text: Binding(
                        get: { projectFieldsBinding.wrappedValue.causeOfAction ?? "" },
                        set: { projectFieldsBinding.wrappedValue.causeOfAction = $0.trimmedNonEmpty }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(NetlasTheme.TypeScale.bodySmall)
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

    // MARK: - Parties & Alias Learning

    private var partiesResolutionSection: some View {
        let personPickerItems: [SearchablePickerItem<UUID>] = store.data.persons
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { person in
                SearchablePickerItem(
                    id: person.id,
                    title: person.name,
                    subtitle: person.aliases.isEmpty ? person.kind.label : "简称：\(person.aliases.joined(separator: "、"))",
                    systemImage: person.kind.isIndividual ? "person" : "building.2",
                    searchTokens: person.aliases
                )
            }

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            sectionLabel("当事人 / 主体识别与简称自学习", systemImage: "person.2.fill")

            VStack(spacing: NetlasTheme.Space.s4) {
                ForEach(proposal.parties) { party in
                    let matchedPerson = party.matchedPersonID.flatMap { id in
                        store.data.persons.first(where: { $0.id == id })
                    }
                    let aliasCandidate = party.rawAliasInDoc.trimmedNonEmpty ?? party.extractedName
                    let canLearnAlias = matchedPerson != nil
                        && matchedPerson!.name.localizedCaseInsensitiveCompare(aliasCandidate) != .orderedSame

                    HStack(spacing: NetlasTheme.Space.s6) {
                        if let role = party.role {
                            NetlasPill(text: role.label, style: .tone(role.netlasTone), size: .compact)
                        }

                        Text(party.extractedName)
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)

                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(NetlasTheme.Text.tertiary)

                        Button {
                            activePartyPickerID = party.id
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: matchedPerson != nil ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(matchedPerson != nil ? NetlasTheme.Semantic.success.foreground : NetlasTheme.Text.secondary)
                                Text(matchedPerson?.name ?? "新建人员")
                                    .font(NetlasTheme.TypeScale.caption)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(NetlasTheme.Radius.sm)))
                        .popover(
                            isPresented: Binding(
                                get: { activePartyPickerID == party.id },
                                set: { if !$0 { activePartyPickerID = nil } }
                            ),
                            arrowEdge: .bottom
                        ) {
                            SearchablePickerPopover(
                                items: personPickerItems,
                                selectedID: party.matchedPersonID,
                                searchPlaceholder: "搜索人员库全称或简称…",
                                emptyText: "未找到已有主体",
                                width: 280,
                                maxListHeight: 240,
                                onSelect: { pid in
                                    controller.selectMatchedPerson(pid, partyItemID: party.id, in: proposal.id)
                                    activePartyPickerID = nil
                                },
                                onDismiss: { activePartyPickerID = nil }
                            )
                        }

                        Spacer(minLength: 4)

                        if canLearnAlias {
                            Toggle(
                                "记住「\(aliasCandidate)」为简称",
                                isOn: Binding(
                                    get: { party.rememberAsAlias },
                                    set: { newVal in
                                        controller.toggleRememberAlias(newVal, partyItemID: party.id, in: proposal.id)
                                    }
                                )
                            )
                            .font(NetlasTheme.TypeScale.caption)
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(.horizontal, NetlasTheme.Space.s8)
                    .padding(.vertical, 5)
                    .background(
                        NetlasTheme.Surface.surfaceSubtle,
                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    )
                }
            }
        }
    }

    // MARK: - Class 3 & Class 4: Nodes + Mutation Strategy + Statutory Anchors

    private var nodesDisambiguationSection: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            sectionLabel("3 & 4 · 时间轴节点、变更策略与法定死线锚点", systemImage: "calendar.badge.clock")

            VStack(spacing: NetlasTheme.Space.s8) {
                ForEach($proposal.proposedNodes) { $node in
                    AIWorkbenchNodeRow(
                        proposalID: proposal.id,
                        controller: controller,
                        targetProjectNodes: targetProjectNodes,
                        node: $node,
                        onHighlightGrounding: onHighlightGrounding
                    )
                }
            }
        }
    }

    // MARK: - Class 5: Field Conflicts

    private var fieldConflictsSection: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            sectionLabel("5 · 跨文档字段冲突裁决", systemImage: "exclamationmark.triangle.fill")

            VStack(spacing: NetlasTheme.Space.s8) {
                ForEach(proposal.fieldConflicts) { conflict in
                    VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                        HStack(spacing: NetlasTheme.Space.s6) {
                            Text(conflict.fieldTitle)
                                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                            if !conflict.isResolved {
                                NetlasPill(
                                    text: "必须人工裁决",
                                    style: .solidTone(NetlasTheme.Semantic.warning),
                                    size: .compact
                                )
                            } else {
                                NetlasPill(
                                    text: "已裁决",
                                    style: .tone(NetlasTheme.Semantic.success),
                                    size: .compact
                                )
                            }
                            Spacer()
                        }

                        Text(conflict.reason)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(spacing: NetlasTheme.Space.s4) {
                            ForEach(conflict.options) { opt in
                                let isChosen = conflict.selectedOptionID == opt.id
                                Button {
                                    controller.selectFieldConflictOption(opt.id, conflictID: conflict.id, in: proposal.id)
                                } label: {
                                    HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
                                        Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(isChosen ? Color.accentColor : NetlasTheme.Text.tertiary)
                                            .padding(.top, 2)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(opt.label)
                                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                                .foregroundStyle(NetlasTheme.Text.primary)
                                            if let desc = opt.sourceDescription.trimmedNonEmpty {
                                                Text(desc)
                                                    .font(NetlasTheme.TypeScale.captionCompactRegular)
                                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .padding(NetlasTheme.Space.s6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        isChosen ? Color.accentColor.opacity(0.12) : NetlasTheme.Surface.surface,
                                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                                            .strokeBorder(
                                                isChosen ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                                                lineWidth: isChosen ? 1 : 0.75
                                            )
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(NetlasTheme.Space.s8)
                    .background(
                        NetlasTheme.Semantic.warning.background,
                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                            .strokeBorder(NetlasTheme.Semantic.warning.border, lineWidth: 0.75)
                    }
                }
            }
        }
    }

    // MARK: - Financial Vouchers

    private var vouchersSection: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            sectionLabel("财务票据与履行核销", systemImage: "yensign.circle.fill")

            VStack(spacing: NetlasTheme.Space.s6) {
                ForEach($proposal.proposedVouchers) { $voucher in
                    HStack(spacing: NetlasTheme.Space.s8) {
                        Toggle("", isOn: $voucher.isSelected)
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                        NetlasPill(
                            text: voucher.kind.label,
                            style: .tone(NetlasTheme.Semantic.info),
                            size: .compact,
                            systemImage: voucher.kind.systemImage
                        )

                        NetlasPill(
                            text: voucher.direction.label,
                            style: .tone(voucher.direction == .receivable ? NetlasTheme.Semantic.success : NetlasTheme.Semantic.warning),
                            size: .compact
                        )

                        Text("¥\(AIEntityResolutionEngine.formatCurrency(voucher.amount))")
                            .font(NetlasTheme.TypeScale.bodySmallSemibold)
                            .netlasNumeric()
                            .foregroundStyle(NetlasTheme.Text.primary)

                        if let num = voucher.voucherNumber.trimmedNonEmpty {
                            Text("票号 \(num)")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .netlasNumeric()
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .lineLimit(1)
                        }

                        if let date = voucher.issueDate {
                            Text(Self.ymdFormatter.string(from: date))
                                .font(NetlasTheme.TypeScale.captionCompact)
                                .netlasNumeric()
                                .foregroundStyle(NetlasTheme.Text.tertiary)
                        }

                        if let cp = voucher.counterpartyName.trimmedNonEmpty {
                            Text(cp)
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 4)

                        Toggle("计入已履行", isOn: $voucher.countsTowardFulfilled)
                            .font(NetlasTheme.TypeScale.caption)
                            .toggleStyle(.checkbox)

                        if let grounding = voucher.grounding,
                           grounding.quote.trimmedNonEmpty != nil || grounding.boundingBox != nil {
                            Button {
                                onHighlightGrounding(grounding)
                            } label: {
                                Image(systemName: "text.viewfinder")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                            .help("查看票据原文依据")
                        }
                    }
                    .padding(.horizontal, NetlasTheme.Space.s8)
                    .padding(.vertical, NetlasTheme.Space.s6)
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
        }
    }

    // MARK: - Copyable Notice Draft

    private func noticeDraftSection(_ draft: AINoticeDraft) -> some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            HStack {
                sectionLabel("告知 / 汇报文案草稿", systemImage: "doc.plaintext.fill")
                if let recipient = draft.recipientSuggestion.trimmedNonEmpty {
                    NetlasPill(text: "发送对象：\(recipient)", style: .subtle, size: .compact)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(draft.title)\n\n\(draft.body)", forType: .string)
                    copiedNoticeDraft = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        copiedNoticeDraft = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedNoticeDraft ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(copiedNoticeDraft ? "已复制文案" : "复制文案")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: copiedNoticeDraft ? .accent : .subtle,
                    shape: .roundedRect(NetlasTheme.Radius.sm)
                ))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(draft.title)
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .textSelection(.enabled)
                Text(draft.body)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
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

    // MARK: - Helpers

    private func sectionLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: NetlasTheme.Space.s4) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(NetlasTheme.Text.secondary)
            Text(title)
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(NetlasTheme.Text.secondary)
        }
    }

    private func confidenceTone(_ level: AIConfidenceLevel) -> NetlasTone {
        switch level {
        case .high: return NetlasTheme.Semantic.success
        case .medium: return NetlasTheme.Semantic.info
        case .low: return NetlasTheme.Semantic.warning
        }
    }
}

// MARK: - Node Disambiguation Row (Class 3 + Class 4)

private struct AIWorkbenchNodeRow: View {
    let proposalID: UUID
    let controller: AIIngestionController
    let targetProjectNodes: [Node]
    @Binding var node: AIProposedNodeItem
    let onHighlightGrounding: (AIGroundedSpan) -> Void

    @State private var showManualAnchorDatePicker = false
    @State private var showPlannedDatePicker = false
    @State private var showRescheduleTargetPicker = false
    @State private var showFollowUpTargetPicker = false

    private static let ymdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let ymdTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private var resolvedDeadlineText: String {
        if let dates = node.resolvedDates() {
            return node.includesTime
                ? Self.ymdTimeFormatter.string(from: dates.end)
                : Self.ymdFormatter.string(from: dates.end)
        }
        return "待确定日期"
    }

    private var existingNodePickerItems: [SearchablePickerItem<UUID>] {
        targetProjectNodes.map { existing in
            SearchablePickerItem(
                id: existing.id,
                title: existing.title,
                subtitle: "截止：\(Self.ymdFormatter.string(from: existing.end)) · \(existing.status.label)",
                systemImage: existing.kind.systemImage
            )
        }
    }

    private var isRescheduleSelected: Bool {
        if case .rescheduleExisting = node.mutationStrategy { return true }
        return false
    }

    private var isFollowUpSelected: Bool {
        if case .createFollowUpLinked = node.mutationStrategy { return true }
        return false
    }

    private var isCreateNewSelected: Bool {
        if case .createNew = node.mutationStrategy { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            // Row 1: Checkbox + Editable Title + DeadlineKind + Date + Grounding
            HStack(spacing: NetlasTheme.Space.s6) {
                Toggle("", isOn: $node.isSelected)
                    .labelsHidden()
                    .toggleStyle(.checkbox)

                TextField("节点标题", text: $node.title)
                    .textFieldStyle(.roundedBorder)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)

                Picker("期限性质", selection: $node.deadlineKind) {
                    ForEach(DeadlineKind.allCases) { dk in
                        Text(dk.label).tag(dk)
                    }
                }
                .labelsHidden()
                .frame(width: 96)

                if node.deadlineKind == .planned {
                    Button {
                        showPlannedDatePicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "calendar")
                                .font(.system(size: 10, weight: .semibold))
                            Text(resolvedDeadlineText)
                                .font(NetlasTheme.TypeScale.caption)
                                .netlasNumeric()
                        }
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(NetlasTheme.Radius.sm)))
                    .popover(isPresented: $showPlannedDatePicker, arrowEdge: .bottom) {
                        CalendarDatePicker(
                            selection: Binding(
                                get: { node.end ?? Date() },
                                set: { newDate in
                                    node.end = newDate
                                    if let start = node.start, start > newDate {
                                        node.start = newDate
                                    } else if node.start == nil {
                                        node.start = newDate
                                    }
                                }
                            ),
                            onPick: { showPlannedDatePicker = false }
                        )
                        .padding(12)
                    }
                } else {
                    NetlasPill(
                        text: resolvedDeadlineText,
                        style: node.isMissingStatutoryAnchor ? .solidTone(NetlasTheme.Semantic.overdue) : .tone(NetlasTheme.Semantic.warning),
                        size: .regular,
                        systemImage: "exclamationmark.shield.fill",
                        numeric: true
                    )
                }

                if let amount = node.amount, amount > 0 {
                    NetlasPill(
                        text: "¥\(AIEntityResolutionEngine.formatCurrency(amount))",
                        style: .tone(NetlasTheme.Semantic.info),
                        size: .compact,
                        numeric: true
                    )
                }

                if let grounding = node.grounding,
                   grounding.quote.trimmedNonEmpty != nil || grounding.boundingBox != nil {
                    Button {
                        onHighlightGrounding(grounding)
                    } label: {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                    .help(grounding.quote.trimmedNonEmpty.map { "定位依据：\($0)" } ?? "定位原文依据")
                }
            }

            // Class 3: Node Mutation Strategy Pills (shown whenever target is existing case with nodes or non-default strategy)
            if !targetProjectNodes.isEmpty || !isCreateNewSelected {
                mutationStrategyBar
            }

            // Class 4: Statutory Deadline Rule & Cross-Doc Anchor Selector
            if node.deadlineKind == .statutory || node.statutorySpec != nil {
                statutoryAnchorBox
            }

            if let fuzzy = node.fuzzyTimeExpression.trimmedNonEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "clock.badge.questionmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.info.foreground)
                    Text("识别到相对时间表述「\(fuzzy)」，请核对上方解析后的具体日期。")
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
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
                .strokeBorder(
                    node.isSelected && node.isMissingStatutoryAnchor
                        ? NetlasTheme.Semantic.overdue.border
                        : NetlasTheme.Stroke.subtle,
                    lineWidth: node.isSelected && node.isMissingStatutoryAnchor ? 1.25 : 0.75
                )
        }
    }

    private var mutationStrategyBar: some View {
        let rescheduleTitle: String = {
            if case .rescheduleExisting(_, let title, let oldEnd) = node.mutationStrategy {
                return "改期已有节点：\(title)（原 \(Self.ymdFormatter.string(from: oldEnd))）"
            }
            return "改期已有节点…"
        }()

        let followUpTitle: String = {
            if case .createFollowUpLinked(_, let predTitle, _) = node.mutationStrategy {
                return "新建后续关联节点（接续：\(predTitle)）"
            }
            return "新建后续关联节点…"
        }()

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: NetlasTheme.Space.s6) {
                strategyPill(title: rescheduleTitle, isSelected: isRescheduleSelected) {
                    if case .rescheduleExisting = node.mutationStrategy {
                        showRescheduleTargetPicker = true
                    } else if let first = targetProjectNodes.first(where: { $0.status != .done }) ?? targetProjectNodes.first {
                        controller.selectNodeMutationStrategy(
                            .rescheduleExisting(existingNodeID: first.id, existingTitle: first.title, oldEnd: first.end),
                            nodeItemID: node.id,
                            in: proposalID
                        )
                        if targetProjectNodes.count > 1 {
                            showRescheduleTargetPicker = true
                        }
                    }
                }
                .popover(isPresented: $showRescheduleTargetPicker, arrowEdge: .bottom) {
                    SearchablePickerPopover(
                        items: existingNodePickerItems,
                        selectedID: {
                            if case .rescheduleExisting(let id, _, _) = node.mutationStrategy { return id }
                            return nil
                        }(),
                        searchPlaceholder: "选择要改期的已有节点…",
                        width: 280,
                        maxListHeight: 220,
                        onSelect: { existingID in
                            if let target = targetProjectNodes.first(where: { $0.id == existingID }) {
                                controller.selectNodeMutationStrategy(
                                    .rescheduleExisting(existingNodeID: target.id, existingTitle: target.title, oldEnd: target.end),
                                    nodeItemID: node.id,
                                    in: proposalID
                                )
                            }
                            showRescheduleTargetPicker = false
                        },
                        onDismiss: { showRescheduleTargetPicker = false }
                    )
                }

                strategyPill(title: followUpTitle, isSelected: isFollowUpSelected) {
                    if case .createFollowUpLinked = node.mutationStrategy {
                        showFollowUpTargetPicker = true
                    } else if let first = targetProjectNodes.last {
                        controller.selectNodeMutationStrategy(
                            .createFollowUpLinked(predecessorNodeID: first.id, predecessorTitle: first.title, linkKind: .dependency),
                            nodeItemID: node.id,
                            in: proposalID
                        )
                        if targetProjectNodes.count > 1 {
                            showFollowUpTargetPicker = true
                        }
                    }
                }
                .popover(isPresented: $showFollowUpTargetPicker, arrowEdge: .bottom) {
                    SearchablePickerPopover(
                        items: existingNodePickerItems,
                        selectedID: {
                            if case .createFollowUpLinked(let id, _, _) = node.mutationStrategy { return id }
                            return nil
                        }(),
                        searchPlaceholder: "选择前置关联节点…",
                        width: 280,
                        maxListHeight: 220,
                        onSelect: { predID in
                            if let pred = targetProjectNodes.first(where: { $0.id == predID }) {
                                controller.selectNodeMutationStrategy(
                                    .createFollowUpLinked(predecessorNodeID: pred.id, predecessorTitle: pred.title, linkKind: .dependency),
                                    nodeItemID: node.id,
                                    in: proposalID
                                )
                            }
                            showFollowUpTargetPicker = false
                        },
                        onDismiss: { showFollowUpTargetPicker = false }
                    )
                }

                strategyPill(title: "独立新建节点", isSelected: isCreateNewSelected) {
                    controller.selectNodeMutationStrategy(.createNew, nodeItemID: node.id, in: proposalID)
                }
            }
        }
    }

    private func strategyPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(NetlasTheme.TypeScale.captionCompact.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.accentColor : NetlasTheme.Text.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                isSelected ? Color.accentColor.opacity(0.14) : NetlasTheme.Surface.surface,
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    isSelected ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                    lineWidth: 0.75
                )
            }
        }
        .buttonStyle(.plain)
    }

    private var statutoryAnchorBox: some View {
        let computedResult: StatutoryDeadlineResult? = node.statutorySpec.map { spec in
            var effective = spec
            if let selectedID = node.selectedDateAnchorID,
               let cand = node.dateAnchorCandidates.first(where: { $0.id == selectedID }) {
                effective.anchorDate = cand.date
            }
            return StatutoryDeadlineCalculator.compute(spec: effective)
        }
        let isMissing = node.isMissingStatutoryAnchor
        let tone = isMissing ? NetlasTheme.Semantic.overdue : NetlasTheme.Semantic.info

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
                Image(systemName: isMissing ? "exclamationmark.octagon.fill" : "checkmark.shield.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tone.foreground)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    if let spec = node.statutorySpec {
                        Text("法定期间：\(spec.triggerEvent) · \(spec.periodDays) 日" + (spec.statutoryBasis.trimmedNonEmpty.map { "（\($0)）" } ?? ""))
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                            .foregroundStyle(tone.foreground)
                    } else {
                        Text("法定死线节点（自动附加 7天 / 3天 / 1天 / 当日四级提醒）")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                            .foregroundStyle(tone.foreground)
                    }

                    Text(computedResult?.explanation ?? "缺少送达/起算基准日，请点选下方跨文档送达基准日或手动指定日期。")
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(isMissing ? tone.foreground : NetlasTheme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button {
                    showManualAnchorDatePicker = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar.badge.plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text(isMissing ? "填写送达基准日" : "修改基准日")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: isMissing ? .destructive : .subtle,
                    shape: .roundedRect(NetlasTheme.Radius.sm)
                ))
                .popover(isPresented: $showManualAnchorDatePicker, arrowEdge: .bottom) {
                    CalendarDatePicker(
                        selection: Binding(
                            get: {
                                node.statutorySpec?.anchorDate
                                    ?? node.dateAnchorCandidates.first(where: { $0.id == node.selectedDateAnchorID })?.date
                                    ?? Date()
                            },
                            set: { picked in
                                controller.setManualStatutoryAnchorDate(picked, nodeItemID: node.id, in: proposalID)
                            }
                        ),
                        onPick: { showManualAnchorDatePicker = false }
                    )
                    .padding(12)
                }
            }

            if !node.dateAnchorCandidates.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        ForEach(node.dateAnchorCandidates) { cand in
                            let isPicked = node.selectedDateAnchorID == cand.id
                            Button {
                                controller.selectStatutoryAnchor(cand.id, nodeItemID: node.id, in: proposalID)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isPicked ? "largecircle.fill.circle" : "circle")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("\(cand.label)：\(Self.ymdFormatter.string(from: cand.date))")
                                        .font(NetlasTheme.TypeScale.captionCompact.weight(isPicked ? .semibold : .medium))
                                        .netlasNumeric()
                                    if cand.isRecommended {
                                        Text("跨文档锚点")
                                            .font(NetlasTheme.TypeScale.captionCompact)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                                    }
                                }
                                .foregroundStyle(isPicked ? Color.accentColor : NetlasTheme.Text.primary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(
                                    isPicked ? Color.accentColor.opacity(0.14) : NetlasTheme.Surface.surface,
                                    in: Capsule()
                                )
                                .overlay {
                                    Capsule().strokeBorder(
                                        isPicked ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                                        lineWidth: 0.75
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                            .help("来源：\(cand.sourceDocumentName)")
                        }
                    }
                }
            }
        }
        .padding(NetlasTheme.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tone.background,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                .strokeBorder(tone.border, lineWidth: 0.75)
        }
    }
}
