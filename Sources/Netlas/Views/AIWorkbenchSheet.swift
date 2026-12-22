import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared Pasteboard & Drag-Drop Ingestion Helpers

extension AppStore {
    /// 读取系统剪贴板中的文件 URL、截图图像（PNG/TIFF）或文本，打开 AI 工作台并启动识别。
    @MainActor
    func ingestPasteboardWithAI(lockingProjectID: UUID? = nil) {
        let pasteboard = NSPasteboard.general
        let effectiveLock = lockingProjectID ?? aiController.lockedProjectID

        // 1. 剪贴板文件 URL
        if let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            ingestDroppedURLsWithAI(fileURLs, lockingProjectID: effectiveLock)
            return
        }

        // 2. 剪贴板图像（PNG 优先，其次 TIFF 转 PNG）
        if let pngData = Self.extractPasteboardPNGData(from: pasteboard) {
            aiController.lockedProjectID = effectiveLock
            isAIWorkbenchPresented = true
            let timestamp = Self.captureTimestampString()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.aiController.ingestImageData(
                    pngData,
                    suggestedName: "剪贴板截图-\(timestamp).png",
                    lockedProjectID: effectiveLock
                )
            }
            return
        }

        // 3. 剪贴板纯文本
        if let text = pasteboard.string(forType: .string)?.trimmedNonEmpty {
            aiController.lockedProjectID = effectiveLock
            isAIWorkbenchPresented = true
            let timestamp = Self.captureTimestampString()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.aiController.ingestPastedText(
                    text,
                    suggestedName: "粘贴文本-\(timestamp).txt",
                    lockedProjectID: effectiveLock
                )
            }
            return
        }

        // 剪贴板为空时仍打开工作台并给出轻反馈
        openAIWorkbench(lockingProjectID: effectiveLock)
        showFeedback(
            icon: "doc.on.clipboard",
            tint: NetlasTheme.Semantic.warning.foreground,
            message: "剪贴板中暂无可识别的文件、截图或文本",
            canUndo: false,
            duration: 3.0
        )
    }

    /// 接收 SwiftUI `.onDrop` 传入的 `NSItemProvider` 列表（支持文件 URL 与原始截图图像）。
    @MainActor
    func handleAIDrop(providers: [NSItemProvider], lockingProjectID: UUID? = nil) -> Bool {
        let supportedTypes: [UTType] = [.fileURL, .pdf, .png, .jpeg, .tiff, .image]
        let matching = providers.filter { provider in
            supportedTypes.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        }
        guard !matching.isEmpty else { return false }

        let effectiveLock = lockingProjectID
        let collector = AIDropPayloadCollector()
        let group = DispatchGroup()

        for provider in matching {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    if let data,
                       let pathString = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       let url = URL(string: pathString),
                       url.isFileURL {
                        collector.appendURL(url)
                    }
                    group.leave()
                }
            } else if let imageType = [UTType.png, .jpeg, .tiff, .image].first(where: {
                provider.hasItemConformingToTypeIdentifier($0.identifier)
            }) {
                let suggested = provider.suggestedName?.trimmedNonEmpty ?? "拖入截图"
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: imageType.identifier) { data, _ in
                    if let data, let pngData = AppStore.convertImageDataToPNG(data) {
                        collector.appendImage(pngData, name: "\(suggested).png")
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let (urls, images) = collector.snapshot()
                guard !urls.isEmpty || !images.isEmpty else { return }
                self.aiController.lockedProjectID = effectiveLock
                self.isAIWorkbenchPresented = true
                if !urls.isEmpty {
                    await self.aiController.ingestFiles(urls: urls, lockedProjectID: effectiveLock)
                }
                for image in images {
                    await self.aiController.ingestImageData(
                        image.data,
                        suggestedName: image.name,
                        lockedProjectID: effectiveLock
                    )
                }
            }
        }
        return true
    }

    private static func extractPasteboardPNGData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
            return convertImageDataToPNG(tiff)
        }
        if let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation {
            return convertImageDataToPNG(tiff)
        }
        return nil
    }

    nonisolated fileprivate static func convertImageDataToPNG(_ rawData: Data) -> Data? {
        if rawData.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return rawData
        }
        guard let rep = NSBitmapImageRep(data: rawData) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private static func captureTimestampString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HHmmss"
        return formatter.string(from: Date())
    }
}

private final class AIDropPayloadCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    private var images: [(data: Data, name: String)] = []

    func appendURL(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func appendImage(_ data: Data, name: String) {
        lock.lock()
        images.append((data, name))
        lock.unlock()
    }

    func snapshot() -> ([URL], [(data: Data, name: String)]) {
        lock.lock()
        defer { lock.unlock() }
        return (urls, images)
    }
}

// MARK: - AI Document & Screenshot Ingestion Workbench Sheet

/// macOS Tahoe Liquid Glass 风格「AI 智能识别工作台」：批量文档/截图预处理、原件高亮溯源与 5 类交互消歧审核。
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
    @EnvironmentObject private var updater: UpdateService
    @Environment(\.dismiss) private var dismiss

    @State private var selectedSourceItemID: UUID?
    @State private var previewPageNumber: Int = 1
    @State private var previewTab: PreviewTab = .image
    @State private var activeGrounding: AIGroundedSpan?
    @State private var listMode: ProposalListMode = .clustered
    @State private var isDropTargeted = false
    @State private var showEndpointSettings = false
    @State private var commitErrorMessage: String?

    private var controller: AIIngestionController { store.aiController }
    private var profileStore: AIProfileStore { store.aiProfileStore }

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

    var body: some View {
        VStack(spacing: 0) {
            topChromeBar
            Divider().opacity(0.5)

            if controller.isProcessing || !controller.sourceItems.isEmpty || controller.statusBanner != nil {
                progressAndStatusBar
                Divider().opacity(0.45)
            }

            HStack(spacing: 0) {
                leftSourceAndPreviewColumn
                    .frame(width: 320)

                Divider().opacity(0.5)

                rightProposalsColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.5)
            bottomCommitBar
        }
        .frame(minWidth: 960, idealWidth: 1040, minHeight: 640, idealHeight: 700)
        .background(WarmCanvasBackground())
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
        .sheet(isPresented: $showEndpointSettings) {
            WorkspaceSettingsSheet(store: store, initialTab: 4)
                .environmentObject(updater)
        }
    }

    // MARK: - Top Chrome

    private var topChromeBar: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text("AI 智能识别工作台")
                .font(NetlasTheme.TypeScale.title)
                .foregroundStyle(NetlasTheme.Text.primary)

            if let lockedID = controller.lockedProjectID,
               let lockedProject = store.project(with: lockedID) {
                HStack(spacing: NetlasTheme.Space.s4) {
                    Circle()
                        .fill(lockedProject.displayColor)
                        .frame(width: 7, height: 7)
                    Text("归属案件：\(lockedProject.name)")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 170)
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
                .padding(.vertical, 4)
                .background(lockedProject.displayColor.opacity(0.14), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(lockedProject.displayColor.opacity(0.36), lineWidth: 0.75)
                }
            }

            Spacer(minLength: NetlasTheme.Space.s8)

            // Role selector (auto-route vs explicit role)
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
                    Text(profileStore.autoRouteRoles ? "自动路由角色" : profileStore.selectedRoleProfile.name)
                        .font(NetlasTheme.TypeScale.caption.weight(.medium))
                        .lineLimit(1)
                }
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

            // Active Endpoint + Privacy Pill
            activeEndpointPrivacyPill

            Button("配置端点") {
                showEndpointSettings = true
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(NetlasTheme.Radius.sm)))
            .font(NetlasTheme.TypeScale.caption.weight(.medium))

            Button {
                store.ingestPasteboardWithAI(lockingProjectID: controller.lockedProjectID)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 10, weight: .semibold))
                    Text("粘贴截图/文本")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                }
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(NetlasTheme.Radius.sm)))
            .help("读取剪贴板中的图片、文件或文本直接识别（⌥⌘V）")

            Button {
                pickFilesForIngestion()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 10, weight: .semibold))
                    Text("选择文件…")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                }
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .accent, shape: .roundedRect(NetlasTheme.Radius.sm)))

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 5, verticalPadding: 5))
            .help("关闭工作台")
        }
        .padding(.horizontal, NetlasTheme.Space.s16)
        .padding(.vertical, NetlasTheme.Space.s12)
        .background(NetlasTheme.Surface.headerBar)
    }

    private var activeEndpointPrivacyPill: some View {
        let ep = profileStore.activeEndpoint
        let mode: AIPrivacyMode = controller.useOfflineHeuristicOnly ? .localOffline : (ep?.privacyMode ?? .localOffline)
        let tone: NetlasTone = {
            switch mode {
            case .localOffline: return NetlasTheme.Semantic.success
            case .cloudRedactedPII: return NetlasTheme.Semantic.info
            case .cloudRawTextOnly, .cloudFullMultimodal: return NetlasTheme.Semantic.warning
            }
        }()
        let label = controller.useOfflineHeuristicOnly
            ? "纯本地规则"
            : "\(ep?.name ?? "未配置") · \(mode.shortBadge)"

        return NetlasPill(
            text: label,
            style: .tone(tone),
            size: .regular,
            systemImage: mode == .localOffline ? "lock.shield.fill" : "shield.lefthalf.filled"
        )
        .help("当前活动端点与隐私策略：\(mode.label)")
    }

    // MARK: - Live 3-Stage Progress & Status Strip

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
                stageStatChip(label: "已跳过重复", count: duplicateCount, active: duplicateCount > 0)
                stageStatChip(label: "AI 识别中", count: extractingCount, active: extractingCount > 0)
                stageStatChip(label: "已完成", count: completedCount, active: completedCount > 0)

                Spacer(minLength: NetlasTheme.Space.s8)

                if usage.totalTokens > 0 || usage.latencyMillis > 0 {
                    Text("Token：输入 \(usage.inputTokens) / 输出 \(usage.outputTokens) · 工具 \(usage.toolCallsCount) 次 · \(usage.latencyMillis)ms")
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
        .background(NetlasTheme.Surface.surfaceSubtle)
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

    // MARK: - Left Column: Source Queue & Grounded Preview

    private var leftSourceAndPreviewColumn: some View {
        VStack(spacing: 0) {
            // Top: Drop Zone + Queue
            VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                HStack {
                    Text("来源队列（\(controller.sourceItems.count)）")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .netlasNumeric()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    Spacer()
                    if !controller.sourceItems.isEmpty {
                        Button("重置") {
                            controller.resetAll()
                            selectedSourceItemID = nil
                            activeGrounding = nil
                            commitErrorMessage = nil
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(NetlasTheme.Radius.sm)))
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                    }
                }
                .padding(.horizontal, NetlasTheme.Space.s12)
                .padding(.top, NetlasTheme.Space.s8)

                // Compact drop zone
                dropZoneBanner
                    .padding(.horizontal, NetlasTheme.Space.s12)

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
            .frame(minHeight: 190, maxHeight: 280)

            Divider().opacity(0.5)

            // Bottom: Grounded Source Preview Inspector
            sourcePreviewInspector
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(NetlasTheme.Surface.surfaceSubtle.opacity(0.55))
        .onDrop(of: [.fileURL, .pdf, .png, .jpeg, .tiff, .image], isTargeted: $isDropTargeted) { providers in
            store.handleAIDrop(providers: providers, lockingProjectID: controller.lockedProjectID)
        }
    }

    private var dropZoneBanner: some View {
        Button {
            pickFilesForIngestion()
        } label: {
            HStack(spacing: NetlasTheme.Space.s8) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : NetlasTheme.Text.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isDropTargeted ? "松开立即加入本地解析与 AI 队列" : "拖入 PDF / Excel / Word / 发票 / 截图")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(isDropTargeted ? Color.accentColor : NetlasTheme.Text.primary)
                    Text("支持多份批量导入、重复指纹自动去重")
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s8)
            .frame(maxWidth: .infinity)
            .background(
                isDropTargeted ? Color.accentColor.opacity(0.12) : NetlasTheme.Surface.surface,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : NetlasTheme.Stroke.standard,
                        style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [4, 3])
                    )
            }
        }
        .buttonStyle(.plain)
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
            isSelected ? Color.accentColor.opacity(0.11) : NetlasTheme.Surface.surface,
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

    // MARK: - Grounded Source Preview Inspector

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

    // MARK: - Right Column: Clustered & Risk-Sorted Proposals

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
            .background(NetlasTheme.Surface.headerBar.opacity(0.65))

            Divider().opacity(0.45)

            if controller.proposals.isEmpty {
                emptyProposalsState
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
        .onDrop(of: [.fileURL, .pdf, .png, .jpeg, .tiff, .image], isTargeted: $isDropTargeted) { providers in
            store.handleAIDrop(providers: providers, lockingProjectID: controller.lockedProjectID)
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

    private var emptyProposalsState: some View {
        VStack(spacing: NetlasTheme.Space.s12) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Color.accentColor.opacity(0.75))

            Text("拖入法律文书、Excel 台账、财务票据或粘贴聊天截图")
                .font(NetlasTheme.TypeScale.section)
                .foregroundStyle(NetlasTheme.Text.primary)

            Text("支持 PDF（传票/判决/裁定/送达回证）、XLSX、DOCX、PNG/JPG/HEIC 截图与纯文本。\n本地自动完成 OCR 与 PII 脱敏，所有法定死线与案件归属经您确认后单事务双署名入库。")
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            HStack(spacing: NetlasTheme.Space.s8) {
                Button("选择文件…") {
                    pickFilesForIngestion()
                }
                .buttonStyle(.borderedProminent)

                Button("粘贴剪贴板截图/文本 (⌥⌘V)") {
                    store.ingestPasteboardWithAI(lockingProjectID: controller.lockedProjectID)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(NetlasTheme.Space.s24)
    }

    // MARK: - Bottom Dual-Attribution Commit Bar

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
                // Dual-Attribution Signature Preview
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
        .background(NetlasTheme.Surface.headerBar)
    }

    // MARK: - Actions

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
            store.showAIIngestFeedback(
                message: report.summaryMessage,
                canUndo: report.auditEntryID != nil
            )
            // 若已全部提交且无保留草稿，自动关闭工作台
            if controller.proposals.isEmpty && report.noticeDrafts.isEmpty {
                dismiss()
            }
        case .failure(let error):
            commitErrorMessage = error.localizedDescription
        }
    }
}
