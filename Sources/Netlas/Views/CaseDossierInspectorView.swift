import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum DossierTab: String, CaseIterable, Identifiable {
    case overview
    case activity

    var id: String { rawValue }
}

/// 右侧案件卷宗概览抽屉：展示案件风险提示、标的与履行进度、审级程序与案号、
/// 当事人与办案团队、案情摘要与登记信息、本地卷宗入口及快捷操作。
struct CaseDossierInspectorView: View {
    let store: AppStore
    let projectID: UUID?

    @State private var activeTab: DossierTab = .overview
    @State private var isAIDropTargeted = false

    var body: some View {
        Group {
            if let projectID, let project = store.project(with: projectID) {
                dossier(project: project)
            } else {
                unavailableState
            }
        }
        .onChange(of: store.isInspectorOpen) { _, isOpen in
            if !isOpen {
                activeTab = .overview
            }
        }
    }

    private var unavailableState: some View {
        ContentUnavailableView {
            Label("未选择\(store.vocabulary.projectNoun)", systemImage: "doc.text.magnifyingglass")
        } description: {
            Text("在侧栏或节点详情中点击\(store.vocabulary.projectNoun)名称，即可查看完整卷宗概览。")
        }
        .background(WarmCanvasBackground())
    }

    private func dossier(project: Project) -> some View {
        let _ = store.auditStore.auditRevision
        let auditCount = store.auditStore.entries(forProjectID: project.id).count
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                CaseDossierHeaderBar(
                    project: project,
                    projectNoun: store.vocabulary.projectNoun,
                    onAIIngest: { store.openAIWorkbench(lockingProjectID: project.id) },
                    onEdit: { store.editingProjectID = project.id },
                    onClose: { store.closeInspector() }
                )
                .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)

                HStack {
                    CapsuleSegmentedPicker(
                        items: [
                            .init(value: DossierTab.overview, title: "卷宗概览"),
                            .init(
                                value: DossierTab.activity,
                                title: auditCount > 0 ? "操作记录 (\(auditCount))" : "操作记录"
                            ),
                        ],
                        selection: $activeTab
                    )
                    .padding(2)
                    .background(NetlasTheme.Control.fill, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, NetlasTheme.Space.s12)
                .padding(.bottom, NetlasTheme.Space.s8)
                .background(NetlasTheme.Surface.headerBar)
            }
            Divider().opacity(0.45)

            if activeTab == .overview {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: NetlasTheme.Space.s12) {
                        if !project.riskHighlights.isEmpty {
                            DossierRiskHighlightsCard(highlights: project.riskHighlights)
                        }

                        if (project.financials != nil && !(project.financials?.isEmpty ?? true)) || !project.vouchers.isEmpty {
                            DossierFinancialsCard(
                                store: store,
                                project: project,
                                financials: project.financials ?? CaseFinancials(),
                                accentColor: project.displayColor
                            )
                        }

                        DossierProceedingsCard(store: store, project: project)

                        DossierPartiesAndHandlersCard(store: store, project: project)

                        if hasSummaryOrRegistrationInfo(project) {
                            DossierSummaryAndRegistrationCard(project: project)
                        }

                        DossierFolderAndActionsCard(
                            store: store,
                            project: project,
                            auditCount: auditCount
                        )
                    }
                    .padding(NetlasTheme.Space.s12)
                }
            } else {
                ContextualActivityTimelineView(
                    store: store,
                    scope: .project(projectID: project.id)
                )
            }
        }
        .background(WarmCanvasBackground())
        .overlay {
            if isAIDropTargeted {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .overlay(alignment: .bottom) {
                        NetlasPill(
                            text: "松开以 AI 识别并归入「\(project.name)」",
                            style: .solid(Color.accentColor),
                            size: .regular,
                            systemImage: "sparkles"
                        )
                        .padding(.bottom, 16)
                    }
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .pdf, .png, .jpeg, .tiff, .image], isTargeted: $isAIDropTargeted) { providers in
            store.handleAIDrop(providers: providers, lockingProjectID: project.id)
        }
    }

    private func hasSummaryOrRegistrationInfo(_ project: Project) -> Bool {
        project.causeOfAction.trimmedNonEmpty != nil
            || project.ledgerCauseOfAction != nil
            || project.businessProject.trimmedNonEmpty != nil
            || project.registrationUnit.trimmedNonEmpty != nil
            || project.ledgerRegistrationUnit != nil
            || project.registrationDate != nil
            || project.ledgerRegistrationDate != nil
            || project.caseSummary.trimmedNonEmpty != nil
            || project.ledgerCaseSummary != nil
            || project.extraNote.trimmedNonEmpty != nil
            || project.ledgerExtraNote != nil
    }
}

// MARK: - Header Bar

private struct CaseDossierHeaderBar: View {
    let project: Project
    let projectNoun: String
    let onAIIngest: () -> Void
    let onEdit: () -> Void
    let onClose: () -> Void

    private var statusStyle: NetlasPillStyle {
        switch project.caseStatus {
        case .active:
            return .tinted(project.displayColor)
        case .monitoring:
            return .tinted(NetlasTheme.Semantic.info.foreground)
        case .closed:
            return .tinted(NetlasTheme.Semantic.archived)
        }
    }

    var body: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            NetlasCaseMonogramBadge(
                name: project.name,
                color: project.displayColor
            )

            Text(project.name)
                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if let archive = project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber {
                NetlasPill(
                    text: archive,
                    style: .subtle,
                    size: .compact,
                    numeric: true
                )
            }

            NetlasPill(
                text: project.caseStatus.label,
                style: statusStyle,
                size: .compact
            )

            Spacer(minLength: NetlasTheme.Space.s4)

            Button(action: onAIIngest) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 5,
                verticalPadding: 5
            ))
            .help("AI 识别文书或截图归入本\(projectNoun)")

            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 5,
                verticalPadding: 5
            ))
            .help("编辑\(projectNoun)信息")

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
            .help("收起卷宗概览")
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(NetlasTheme.Surface.headerBar)
    }
}

// MARK: - Shared Card Container

private struct DossierCard<Content: View>: View {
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

// MARK: - 1. 重点风险提示

private struct DossierRiskHighlightsCard: View {
    let highlights: [String]

    var body: some View {
        let tone = NetlasTheme.Semantic.warning
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
            HStack(spacing: NetlasTheme.Space.s6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tone.foreground)
                Text("重点风险提示")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(tone.foreground)
                Spacer(minLength: 0)
                NetlasPill(
                    text: "\(highlights.count)",
                    style: .tone(tone),
                    size: .compact,
                    numeric: true
                )
            }

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                ForEach(Array(highlights.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
                        Circle()
                            .fill(tone.foreground)
                            .frame(width: 5, height: 5)
                            .padding(.top, 5)
                        Text(item)
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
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

// MARK: - 2. 标的与履行进度

private struct DossierFinancialsCard: View {
    let store: AppStore
    let project: Project
    let financials: CaseFinancials
    let accentColor: Color

    private static let amountFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    private static let voucherDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private var attachmentByID: [UUID: DocumentAttachment] {
        var map: [UUID: DocumentAttachment] = [:]
        for node in store.nodes(in: project.id) {
            for att in node.attachments where map[att.id] == nil {
                map[att.id] = att
            }
        }
        return map
    }

    var body: some View {
        let directionBadge: AnyView? = financials.direction.map { dir in
            let tone = dir == .receivable ? NetlasTheme.Semantic.success : NetlasTheme.Semantic.warning
            return AnyView(NetlasPill(text: dir.label, style: .tone(tone), size: .regular))
        }

        DossierCard("标的与履行进度", trailing: directionBadge) {
            VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                if let claim = financials.claimAmount {
                    amountRow(label: "诉讼标的", value: claim)
                }
                if let frozen = financials.frozenAmount {
                    amountRow(label: "保全/冻结", value: frozen)
                }
                if let fulfilled = financials.fulfilledAmount {
                    amountRow(label: "已履行金额", value: fulfilled)
                }
            }

            if let claim = financials.claimAmount,
               claim > 0,
               let fulfilled = financials.fulfilledAmount {
                let rawRatio = fulfilled / claim
                let clamped = min(max(rawRatio, 0), 1)
                let percent = Int((clamped * 100).rounded())

                VStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
                    HStack {
                        Text("履行比例")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        Spacer(minLength: 0)
                        Text("\(percent)%")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                            .netlasNumeric()
                            .foregroundStyle(clamped >= 1 ? NetlasTheme.Semantic.success.foreground : accentColor)
                    }

                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(NetlasTheme.Surface.surfaceSubtle)
                            Capsule()
                                .fill(clamped >= 1 ? NetlasTheme.Semantic.success.foreground : accentColor)
                                .frame(width: max(clamped > 0 ? 4 : 0, proxy.size.width * CGFloat(clamped)))
                        }
                    }
                    .frame(height: 6)
                }
                .padding(.top, NetlasTheme.Space.s2)
            }

            if let feeNote = financials.attorneyFeeNote.trimmedNonEmpty {
                Divider().opacity(0.35)
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                    Text("律师费说明")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    Text(feeNote)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            if !project.vouchers.isEmpty {
                let attachments = attachmentByID
                Divider().opacity(0.35)
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                    HStack {
                        Text("关联财务票据（\(project.vouchers.count)）")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                            .netlasNumeric()
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        Spacer()
                    }

                    ForEach(project.vouchers) { voucher in
                        voucherRow(voucher, attachment: voucher.attachmentID.flatMap { attachments[$0] })
                    }
                }
            }
        }
    }

    private func voucherRow(_ voucher: FinancialVoucher, attachment: DocumentAttachment?) -> some View {
        let directionTone = voucher.direction == .receivable ? NetlasTheme.Semantic.success : NetlasTheme.Semantic.warning
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: NetlasTheme.Space.s6) {
                NetlasPill(
                    text: voucher.kind.label,
                    style: .tone(NetlasTheme.Semantic.info),
                    size: .compact,
                    systemImage: voucher.kind.systemImage
                )
                NetlasPill(
                    text: voucher.direction.label,
                    style: .tone(directionTone),
                    size: .compact
                )
                Spacer(minLength: 4)
                Text(formatCurrency(voucher.amount))
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .netlasNumeric()
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .textSelection(.enabled)
            }

            HStack(spacing: NetlasTheme.Space.s6) {
                if let num = voucher.voucherNumber.trimmedNonEmpty {
                    Text("票号：\(num)")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .netlasNumeric()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                }
                if let issue = voucher.issueDate {
                    Text(Self.voucherDateFormatter.string(from: issue))
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .netlasNumeric()
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                }
                if let cp = voucher.counterpartyName.trimmedNonEmpty {
                    Text(cp)
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }

            if let attachment {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Button {
                        openVoucherAttachment(attachment, revealOnly: false)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "paperclip")
                                .font(.system(size: 10, weight: .semibold))
                            Text(attachment.displayName)
                                .font(NetlasTheme.TypeScale.captionCompact)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(NetlasTheme.Radius.sm), horizontalPadding: 4, verticalPadding: 2))
                    .help("点击打开关联原件")

                    Button {
                        openVoucherAttachment(attachment, revealOnly: true)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                    .help("在 Finder 中显示原件")
                }
            }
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

    private func openVoucherAttachment(_ attachment: DocumentAttachment, revealOnly: Bool) {
        switch DocumentStoreService.resolve(attachment) {
        case .available(let url), .stale(let url, _):
            if revealOnly {
                DocumentStoreService.revealInFinder(url)
            } else {
                DocumentStoreService.open(url)
            }
        case .missing:
            store.showFeedback(
                icon: "exclamationmark.triangle.fill",
                tint: NetlasTheme.Semantic.warning.foreground,
                message: "票据关联原件不存在或已被移动：\(attachment.displayName)",
                canUndo: false,
                duration: 3.5
            )
        }
    }

    private func amountRow(label: String, value: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: NetlasTheme.Space.s8) {
            Text(label)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.secondary)
            Spacer(minLength: NetlasTheme.Space.s4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(formatCurrency(value))
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .netlasNumeric()
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .textSelection(.enabled)
                if value >= 10_000 {
                    Text(String(format: "≈ %.2f 万", value / 10_000.0))
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .netlasNumeric()
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                }
            }
        }
    }

    private func formatCurrency(_ value: Double) -> String {
        let formatted = Self.amountFormatter.string(from: NSNumber(value: value))
            ?? String(format: "%.2f", value)
        return "¥\(formatted)"
    }
}

// MARK: - 3. 审级程序与案号

private struct DossierProceedingsCard: View {
    let store: AppStore
    let project: Project

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    var body: some View {
        let count = project.proceedings.count
        let trailing: AnyView? = count > 0
            ? AnyView(NetlasPill(text: "\(count) 个程序", style: .subtle, size: .compact, numeric: true))
            : nil

        DossierCard("审级程序与案号", trailing: trailing) {
            if !project.proceedings.isEmpty {
                let currentID = project.currentProceeding?.id
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                    ForEach(project.proceedings) { proceeding in
                        proceedingCard(proceeding, isCurrent: proceeding.id == currentID)
                    }
                }
            } else if project.effectiveCaseNumber != nil
                        || project.effectiveCourt != nil
                        || project.effectiveStageLabel != nil
                        || project.ledgerClosedDate != nil {
                fallbackProceedingCard
            } else {
                Text("暂未登记审级程序与案号")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
            }
        }
    }

    private func proceedingCard(_ proceeding: CaseProceeding, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            HStack(spacing: NetlasTheme.Space.s6) {
                NetlasPill(
                    text: proceeding.stage.label,
                    style: isCurrent ? .tinted(project.displayColor) : .subtle,
                    size: .compact
                )
                if isCurrent {
                    NetlasPill(
                        text: "当前",
                        style: .tinted(Color.accentColor),
                        size: .compact
                    )
                }
                Spacer(minLength: 0)
                if let method = proceeding.closureMethod {
                    NetlasPill(
                        text: method.label,
                        style: .subtle,
                        size: .compact
                    )
                }
            }

            if let caseNumber = proceeding.caseNumber.trimmedNonEmpty {
                caseNumberRow(caseNumber)
            }

            if let court = proceeding.court.trimmedNonEmpty {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "building.columns")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .frame(width: 12)
                    Text(court)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            if proceeding.filingDate != nil || proceeding.closedDate != nil {
                HStack(spacing: NetlasTheme.Space.s12) {
                    if let filing = proceeding.filingDate {
                        Text("立案 \(Self.dateFormatter.string(from: filing))")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .netlasNumeric()
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    if let closed = proceeding.closedDate {
                        Text("结案 \(Self.dateFormatter.string(from: closed))")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .netlasNumeric()
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                }
            }

            if let note = proceeding.note.trimmedNonEmpty {
                Text(note)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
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

    private var fallbackProceedingCard: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            if let stage = project.effectiveStageLabel {
                NetlasPill(text: stage, style: .tinted(project.displayColor), size: .compact)
            }
            if let caseNumber = project.effectiveCaseNumber {
                caseNumberRow(caseNumber)
            }
            if let court = project.effectiveCourt {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "building.columns")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .frame(width: 12)
                    Text(court)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if let closedText = project.ledgerClosedDate {
                Text("结案：\(closedText)")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .textSelection(.enabled)
            }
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

    private func caseNumberRow(_ caseNumber: String) -> some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            Text(caseNumber)
                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                .netlasNumeric()
                .foregroundStyle(NetlasTheme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            Spacer(minLength: NetlasTheme.Space.s4)

            Button {
                copyToPasteboard(caseNumber, message: "已复制案号")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 4,
                verticalPadding: 4
            ))
            .help("复制案号")
        }
    }

    private func copyToPasteboard(_ text: String, message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.showFeedback(
            icon: "doc.on.doc.fill",
            tint: .accentColor,
            message: message,
            canUndo: false,
            duration: 2.5
        )
    }
}

// MARK: - 4. 当事人与办案团队

private struct DossierPartiesAndHandlersCard: View {
    let store: AppStore
    let project: Project

    var body: some View {
        let ourParties = project.parties.filter { $0.side == .ours }
        let opposingParties = project.parties.filter { $0.side == .opposing }
        let otherParties = project.parties.filter { $0.side != .ours && $0.side != .opposing }

        let ourLawyers = project.handlers.filter { $0.role == .ourLawyer }
        let opposingLawyers = project.handlers.filter { $0.role == .opposingLawyer }
        let internalContacts = project.handlers.filter { $0.role == .internalContact }

        let totalCount = project.parties.count + project.handlers.count
        let trailing: AnyView? = totalCount > 0
            ? AnyView(NetlasPill(text: "\(totalCount)", style: .subtle, size: .compact, numeric: true))
            : nil

        DossierCard("当事人与办案团队", trailing: trailing) {
            if totalCount == 0 {
                legacyOrEmptyContent
            } else {
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                    if !ourParties.isEmpty || !ourLawyers.isEmpty {
                        teamSection(
                            title: "我方",
                            tint: project.displayColor,
                            parties: ourParties,
                            handlers: ourLawyers
                        )
                    }
                    if !opposingParties.isEmpty || !opposingLawyers.isEmpty {
                        teamSection(
                            title: "对方",
                            tint: NetlasTheme.Semantic.overdue.foreground,
                            parties: opposingParties,
                            handlers: opposingLawyers
                        )
                    }
                    if !otherParties.isEmpty {
                        teamSection(
                            title: "其他当事人",
                            tint: NetlasTheme.Text.secondary,
                            parties: otherParties,
                            handlers: []
                        )
                    }
                    if !internalContacts.isEmpty {
                        teamSection(
                            title: "办案联系人",
                            tint: NetlasTheme.Semantic.warning.foreground,
                            parties: [],
                            handlers: internalContacts
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var legacyOrEmptyContent: some View {
        let hasLegacy = project.clientDisplayText != nil
            || project.ledgerProjectContact != nil
            || project.ledgerLawyerContact != nil
        if hasLegacy {
            VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                if let client = project.clientDisplayText {
                    Text(client)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .textSelection(.enabled)
                }
                if let contact = project.ledgerProjectContact {
                    Text("办案联系人：\(contact)")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .textSelection(.enabled)
                }
                if let lawyer = project.ledgerLawyerContact {
                    Text("律师信息：\(lawyer)")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .textSelection(.enabled)
                }
            }
        } else {
            Text("暂未登记当事人与办案团队")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.tertiary)
        }
    }

    private func teamSection(
        title: String,
        tint: Color,
        parties: [PartyReference],
        handlers: [CaseHandlerReference]
    ) -> some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            Text(title)
                .font(NetlasTheme.TypeScale.captionCompact.weight(.semibold))
                .foregroundStyle(tint)

            ForEach(Array(parties.enumerated()), id: \.offset) { _, party in
                partyRow(party, sideTint: tint)
            }

            ForEach(Array(handlers.enumerated()), id: \.offset) { _, handler in
                handlerRow(handler, roleTint: tint)
            }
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

    private func partyRow(_ party: PartyReference, sideTint: Color) -> some View {
        let person = store.person(id: party.personId)
        let name = person?.name ?? store.personNameMap[party.personId] ?? "未知人员"
        let phone = person?.phone.trimmedNonEmpty

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
            HStack(spacing: NetlasTheme.Space.s6) {
                personLinkButton(personID: party.personId, name: name, icon: person?.kind.systemImage ?? "person.fill", tint: sideTint)

                Spacer(minLength: NetlasTheme.Space.s4)

                if let role = party.role {
                    NetlasPill(text: role.label, style: .tone(role.netlasTone), size: .compact)
                }
            }

            if let phone {
                phoneCopyRow(phone)
            }
        }
    }

    private func handlerRow(_ handler: CaseHandlerReference, roleTint: Color) -> some View {
        let person = store.person(id: handler.personId)
        let name = person?.name ?? store.personNameMap[handler.personId] ?? "未知人员"
        let phone = person?.phone.trimmedNonEmpty
        let lawFirm = person?.lawFirm.trimmedNonEmpty
        let representedName: String? = handler.representedPartyPersonId.flatMap { repID in
            store.person(id: repID)?.name ?? store.personNameMap[repID]
        }

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
            HStack(spacing: NetlasTheme.Space.s6) {
                personLinkButton(
                    personID: handler.personId,
                    name: name,
                    icon: person?.kind.systemImage ?? (handler.role == .internalContact ? "person.crop.circle.badge.checkmark" : "briefcase.fill"),
                    tint: roleTint
                )

                Spacer(minLength: NetlasTheme.Space.s4)

                NetlasPill(text: handler.role.label, style: .tinted(roleTint), size: .compact)
            }

            if let representedName {
                Text("代理：\(representedName)")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .padding(.leading, 18)
            }

            if let lawFirm {
                Text(lawFirm)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .padding(.leading, 18)
                    .textSelection(.enabled)
            }

            if let note = handler.note.trimmedNonEmpty {
                Text(note)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                    .padding(.leading, 18)
                    .textSelection(.enabled)
            }

            if let phone {
                phoneCopyRow(phone)
            }
        }
    }

    private func personLinkButton(personID: UUID, name: String, icon: String, tint: Color) -> some View {
        let exists = store.person(id: personID) != nil
        return Button {
            store.openPerson(personID)
        } label: {
            HStack(spacing: NetlasTheme.Space.s6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 12)
                Text(name)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if exists {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                }
            }
        }
        .buttonStyle(NetlasInteractiveButtonStyle(
            role: .ghost,
            shape: .roundedRect(NetlasTheme.Radius.sm),
            horizontalPadding: NetlasTheme.Space.s4,
            verticalPadding: NetlasTheme.Space.s2
        ))
        .disabled(!exists)
        .help("在人员库中查看「\(name)」")
    }

    private func phoneCopyRow(_ phone: String) -> some View {
        HStack(spacing: NetlasTheme.Space.s4) {
            Image(systemName: "phone")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(NetlasTheme.Text.tertiary)
                .frame(width: 12)
            Text(phone)
                .font(NetlasTheme.TypeScale.captionRegular)
                .netlasNumeric()
                .foregroundStyle(NetlasTheme.Text.secondary)
                .textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(phone, forType: .string)
                store.showFeedback(
                    icon: "doc.on.doc.fill",
                    tint: .accentColor,
                    message: "已复制电话",
                    canUndo: false,
                    duration: 2.5
                )
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 3,
                verticalPadding: 3
            ))
            .help("复制电话号码")
        }
        .padding(.leading, 18)
    }
}

// MARK: - 5. 案情摘要与登记信息

private struct DossierSummaryAndRegistrationCard: View {
    let project: Project

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    var body: some View {
        let cause = project.causeOfAction.trimmedNonEmpty ?? project.ledgerCauseOfAction
        let biz = project.businessProject.trimmedNonEmpty
        let unit = project.registrationUnit.trimmedNonEmpty ?? project.ledgerRegistrationUnit
        let regDateText = project.registrationDate.map { Self.dateFormatter.string(from: $0) }
            ?? project.ledgerRegistrationDate
        let summary = project.caseSummary.trimmedNonEmpty ?? project.ledgerCaseSummary
        let extra = project.extraNote.trimmedNonEmpty ?? project.ledgerExtraNote

        DossierCard("案情摘要与登记信息") {
            VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                if let cause {
                    infoRow(label: "案由", value: cause)
                }
                if let biz {
                    infoRow(label: "涉案项目", value: biz)
                }
                if let unit {
                    HStack(alignment: .firstTextBaseline, spacing: NetlasTheme.Space.s8) {
                        Text("登记单位")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .frame(width: 54, alignment: .leading)
                        HStack(spacing: NetlasTheme.Space.s6) {
                            Text(unit)
                                .font(NetlasTheme.TypeScale.bodySmall)
                                .foregroundStyle(NetlasTheme.Text.primary)
                                .textSelection(.enabled)
                            if project.registrationUnitClosed {
                                NetlasPill(
                                    text: "已注销",
                                    style: .tone(NetlasTheme.Semantic.warning),
                                    size: .compact
                                )
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                if let regDateText {
                    infoRow(label: "登记日期", value: regDateText, numeric: true)
                }

                if let summary {
                    if cause != nil || biz != nil || unit != nil || regDateText != nil {
                        Divider().opacity(0.35)
                    }
                    VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                        Text("案情摘要")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        Text(summary)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(NetlasTheme.Text.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }

                if let extra {
                    Divider().opacity(0.35)
                    VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                        Text("补充备注")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        Text(extra)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func infoRow(label: String, value: String, numeric: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: NetlasTheme.Space.s8) {
            Text(label)
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .frame(width: 54, alignment: .leading)
            Text(value)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.primary)
                .modifier(OptionalNumericModifier(enabled: numeric))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

private struct OptionalNumericModifier: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.monospacedDigit()
        } else {
            content
        }
    }
}

// MARK: - 6. 卷宗与快捷操作

private struct DossierFolderAndActionsCard: View {
    let store: AppStore
    let project: Project
    let auditCount: Int

    var body: some View {
        DossierCard("卷宗与快捷操作") {
            if let folderPath = project.folderPath.trimmedNonEmpty {
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                    HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(project.displayColor)
                            .padding(.top, 2)
                        Text(folderPath)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    Button {
                        let resolved = DocumentStoreService.resolveFolder(
                            path: folderPath,
                            bookmarkData: project.folderBookmarkData
                        ) ?? URL(fileURLWithPath: folderPath)
                        if !NSWorkspace.shared.open(resolved) {
                            store.showFeedback(
                                icon: "exclamationmark.triangle.fill",
                                tint: NetlasTheme.Semantic.warning.foreground,
                                message: "无法打开卷宗文件夹，请检查路径是否存在",
                                canUndo: false,
                                duration: 3.0
                            )
                        }
                    } label: {
                        HStack(spacing: NetlasTheme.Space.s6) {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 11, weight: .semibold))
                            Text("在 Finder 中打开卷宗")
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                        }
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(
                        role: .subtle,
                        shape: .roundedRect(NetlasTheme.Radius.md),
                        horizontalPadding: NetlasTheme.Space.s8,
                        verticalPadding: NetlasTheme.Space.s6,
                        fillsWidth: true
                    ))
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

            VStack(spacing: NetlasTheme.Space.s6) {
                Button {
                    store.openAIWorkbench(lockingProjectID: project.id)
                } label: {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                        Text("AI 识别归入本\(store.vocabulary.projectNoun)")
                            .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .accent,
                    shape: .roundedRect(NetlasTheme.Radius.md),
                    horizontalPadding: NetlasTheme.Space.s12,
                    verticalPadding: NetlasTheme.Space.s6,
                    fillsWidth: true
                ))

                Button {
                    _ = store.requestNewNode(projectID: project.id)
                } label: {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("新建节点")
                            .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .subtle,
                    shape: .roundedRect(NetlasTheme.Radius.md),
                    horizontalPadding: NetlasTheme.Space.s12,
                    verticalPadding: NetlasTheme.Space.s6,
                    fillsWidth: true
                ))

                Button {
                    store.openActivityLog(projectID: project.id)
                } label: {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 11, weight: .semibold))
                        Text("查看操作记录 (\(auditCount))")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .netlasNumeric()
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .subtle,
                    shape: .roundedRect(NetlasTheme.Radius.md),
                    horizontalPadding: NetlasTheme.Space.s12,
                    verticalPadding: NetlasTheme.Space.s6,
                    fillsWidth: true
                ))

                Button {
                    store.editingProjectID = project.id
                } label: {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 11, weight: .semibold))
                        Text("编辑完整\(store.vocabulary.projectNoun)信息…")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .subtle,
                    shape: .roundedRect(NetlasTheme.Radius.md),
                    horizontalPadding: NetlasTheme.Space.s12,
                    verticalPadding: NetlasTheme.Space.s6,
                    fillsWidth: true
                ))
            }
        }
    }
}
