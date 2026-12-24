import Foundation
import Observation

enum AIIngestionItemState: Equatable, Hashable, Sendable {
    case queued
    case parsingLocal
    case skippedDuplicate(IngestedDocumentRecord)
    case extractingAI(roleName: String)
    case completed(proposalCount: Int)
    case failed(String)

    var isInFlight: Bool {
        switch self {
        case .queued, .parsingLocal, .extractingAI:
            return true
        case .skippedDuplicate, .completed, .failed:
            return false
        }
    }

    var isFinished: Bool {
        switch self {
        case .skippedDuplicate, .completed:
            return true
        case .queued, .parsingLocal, .extractingAI, .failed:
            return false
        }
    }

    var statusLabel: String {
        switch self {
        case .queued:
            return "等待识别"
        case .parsingLocal:
            return "本地预处理中"
        case .skippedDuplicate(let record):
            return "已跳过重复文书（原记录：\(record.originalFileName)）"
        case .extractingAI(let roleName):
            return "「\(roleName)」识别中"
        case .completed(let count):
            return "已完成（\(count) 条提案）"
        case .failed(let message):
            return "识别失败：\(message)"
        }
    }
}

struct AIIngestionSourceItem: Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var displayName: String
    var sourceURL: URL?
    var pastedImagePNGData: Data?
    var pastedRawText: String?
    var contentSHA256: String
    var state: AIIngestionItemState
    var prepared: PreparedIngestDocument?
    var tokenUsage: AITokenUsage?
    var usedOfflineFallback: Bool
    var lockedProjectID: UUID?
    var assignedRoleID: UUID?
    var extractedDeliveryDate: Date?
    var extractedDeliveryDateLabel: String?

    init(
        id: UUID = UUID(),
        displayName: String,
        sourceURL: URL? = nil,
        pastedImagePNGData: Data? = nil,
        pastedRawText: String? = nil,
        contentSHA256: String,
        state: AIIngestionItemState = .queued,
        prepared: PreparedIngestDocument? = nil,
        tokenUsage: AITokenUsage? = nil,
        usedOfflineFallback: Bool = false,
        lockedProjectID: UUID? = nil,
        assignedRoleID: UUID? = nil,
        extractedDeliveryDate: Date? = nil,
        extractedDeliveryDateLabel: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.sourceURL = sourceURL
        self.pastedImagePNGData = pastedImagePNGData
        self.pastedRawText = pastedRawText
        self.contentSHA256 = contentSHA256
        self.state = state
        self.prepared = prepared
        self.tokenUsage = tokenUsage
        self.usedOfflineFallback = usedOfflineFallback
        self.lockedProjectID = lockedProjectID
        self.assignedRoleID = assignedRoleID
        self.extractedDeliveryDate = extractedDeliveryDate
        self.extractedDeliveryDateLabel = extractedDeliveryDateLabel
    }
}

struct AIProposalCluster: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case needsDisambiguation
        case existingCase(projectID: UUID, projectName: String, caseNumber: String?)
        case newCase(suggestedName: String)
        case draftOnly
    }

    var id: String
    var kind: Kind
    var title: String
    var proposalIDs: [UUID]
}

struct AICommitReport: Equatable, Hashable, Sendable {
    var auditEntryID: UUID?
    var createdProjectIDs: [UUID]
    var updatedProjectIDs: [UUID]
    var createdNodeIDs: [UUID]
    var rescheduledNodeIDs: [UUID]
    var createdLinkIDs: [UUID]
    var createdVoucherIDs: [UUID]
    var createdPersonIDs: [UUID]
    var updatedPersonAliasIDs: [UUID]
    var recordedDocumentHashes: [String]
    var noticeDrafts: [AINoticeDraft]
    var summaryMessage: String
}

enum AICommitError: Error, LocalizedError, Equatable, Sendable {
    case noSelectedProposals
    case writeProtected(String)
    case unresolvedDisambiguation(proposalTitles: [String])
    case missingStatutoryAnchors(nodeTitles: [String])
    case missingNewCaseName(proposalTitles: [String])
    case targetProjectNotFound(UUID)
    case captureSaveFailed(String)

    var errorDescription: String? {
        switch self {
        case .noSelectedProposals:
            return "尚未勾选任何待入库提案"
        case .writeProtected(let reason):
            return reason
        case .unresolvedDisambiguation(let titles):
            return "以下提案尚未完成归属或冲突消歧：\(titles.joined(separator: "、"))"
        case .missingStatutoryAnchors(let titles):
            return "以下法定死线节点缺少起算基准日，禁止直接入库：\(titles.joined(separator: "、"))"
        case .missingNewCaseName(let titles):
            return "以下新建案件提案缺少案件名称：\(titles.joined(separator: "、"))"
        case .targetProjectNotFound(let id):
            return "目标既有案件不存在（\(id.uuidString)）"
        case .captureSaveFailed(let detail):
            return "无法保存剪贴板截图附件：\(detail)"
        }
    }
}

@MainActor
@Observable
final class AIIngestionController {
    static let maxConcurrentLanes = 3

    private(set) var sourceItems: [AIIngestionSourceItem] = []
    var proposals: [AIExtractionProposal] = []
    var lockedProjectID: UUID? = nil
    var useOfflineHeuristicOnly: Bool = false
    var statusBanner: String? = nil
    private(set) var lastCommitReport: AICommitReport? = nil

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored let profileStore: AIProfileStore
    @ObservationIgnored let providerClient: AIProviderClient
    @ObservationIgnored let capturesDirectoryURL: URL
    @ObservationIgnored private let nowProvider: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var conflictSuppressedVoucherIDs: [UUID: Set<UUID>] = [:]
    @ObservationIgnored private var conflictSuppressedNodeIDs: [UUID: Set<UUID>] = [:]

    var isProcessing: Bool {
        sourceItems.contains { $0.state.isInFlight }
    }

    var totalTokenUsage: AITokenUsage {
        sourceItems.reduce(into: AITokenUsage()) { acc, item in
            guard let u = item.tokenUsage else { return }
            acc.inputTokens += u.inputTokens
            acc.outputTokens += u.outputTokens
            acc.toolCallsCount += u.toolCallsCount
            acc.latencyMillis += u.latencyMillis
        }
    }

    var proposalClusters: [AIProposalCluster] {
        var needsDisambigIDs: [UUID] = []
        var existingOrder: [UUID] = []
        var existingMap: [UUID: [UUID]] = [:]
        var newCaseOrder: [String] = []
        var newCaseNameByKey: [String: String] = [:]
        var newCaseMap: [String: [UUID]] = [:]
        var draftOnlyIDs: [UUID] = []

        for proposal in proposals {
            if proposal.selectedIntent == .draftNoticeOnly {
                draftOnlyIDs.append(proposal.id)
                continue
            }
            switch proposal.targetChoice {
            case .needsUserSelection:
                needsDisambigIDs.append(proposal.id)
            case .existingCase(let projectID):
                if existingMap[projectID] == nil {
                    existingOrder.append(projectID)
                }
                existingMap[projectID, default: []].append(proposal.id)
            case .createNewCase:
                let suggested = proposal.proposedProject?.name.trimmedNonEmpty
                    ?? proposal.sourceDisplayTitle.trimmedNonEmpty
                    ?? "未命名新案件"
                let key = suggested.lowercased()
                if newCaseMap[key] == nil {
                    newCaseOrder.append(key)
                    newCaseNameByKey[key] = suggested
                }
                newCaseMap[key, default: []].append(proposal.id)
            }
        }

        var clusters: [AIProposalCluster] = []
        if !needsDisambigIDs.isEmpty {
            clusters.append(AIProposalCluster(
                id: "cluster-disambig",
                kind: .needsDisambiguation,
                title: "待人工确认归属案件（\(needsDisambigIDs.count)）",
                proposalIDs: needsDisambigIDs
            ))
        }

        for pid in existingOrder {
            let project = store?.data.projects.first(where: { $0.id == pid })
            let name = project?.name ?? "既有案件"
            let docket = project?.effectiveCaseNumber
            clusters.append(AIProposalCluster(
                id: "cluster-existing-\(pid.uuidString)",
                kind: .existingCase(projectID: pid, projectName: name, caseNumber: docket),
                title: docket.map { "\(name)（\($0)）" } ?? name,
                proposalIDs: existingMap[pid] ?? []
            ))
        }

        for key in newCaseOrder {
            let name = newCaseNameByKey[key] ?? "未命名新案件"
            clusters.append(AIProposalCluster(
                id: "cluster-new-\(key)",
                kind: .newCase(suggestedName: name),
                title: "新建案件：\(name)",
                proposalIDs: newCaseMap[key] ?? []
            ))
        }

        if !draftOnlyIDs.isEmpty {
            clusters.append(AIProposalCluster(
                id: "cluster-drafts",
                kind: .draftOnly,
                title: "仅生成告知/汇报草稿（\(draftOnlyIDs.count)）",
                proposalIDs: draftOnlyIDs
            ))
        }
        return clusters
    }

    init(
        store: AppStore,
        profileStore: AIProfileStore,
        transport: (any AIHTTPTransport)? = nil,
        capturesDirectoryURL: URL? = nil,
        nowProvider: @escaping () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.store = store
        self.profileStore = profileStore
        self.providerClient = AIProviderClient(transport: transport ?? URLSessionAIHTTPTransport())
        if let capturesDirectoryURL {
            self.capturesDirectoryURL = capturesDirectoryURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.capturesDirectoryURL = base.appendingPathComponent("Netlas/AI-Captures", isDirectory: true)
        }
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    func ingestFiles(urls: [URL], lockedProjectID: UUID? = nil) async {
        guard !urls.isEmpty else { return }
        let effectiveLock = lockedProjectID ?? self.lockedProjectID

        var toProcess: [PendingIngestJob] = []
        for url in urls {
            let fileName = url.lastPathComponent
            let rawData: Data
            do {
                rawData = try Data(contentsOf: url)
            } catch {
                sourceItems.append(AIIngestionSourceItem(
                    displayName: fileName,
                    sourceURL: url,
                    contentSHA256: "",
                    state: .failed("无法读取文件：\(error.localizedDescription)"),
                    lockedProjectID: effectiveLock
                ))
                continue
            }

            let sha256 = ContentFingerprint.sha256Hex(rawData)
            if let dupRecord = findDuplicateRecord(forSHA256: sha256) {
                sourceItems.append(AIIngestionSourceItem(
                    displayName: fileName,
                    sourceURL: url,
                    contentSHA256: sha256,
                    state: .skippedDuplicate(dupRecord),
                    lockedProjectID: effectiveLock
                ))
                continue
            }

            let item = AIIngestionSourceItem(
                displayName: fileName,
                sourceURL: url,
                contentSHA256: sha256,
                state: .queued,
                lockedProjectID: effectiveLock
            )
            sourceItems.append(item)
            toProcess.append(PendingIngestJob(
                itemID: item.id,
                payload: .fileURL(url),
                lockedProjectID: effectiveLock,
                forcedRoleID: nil
            ))
        }

        await runBoundedBatch(toProcess)
    }

    func ingestImageData(
        _ data: Data,
        suggestedName: String = "剪贴板截图.png",
        lockedProjectID: UUID? = nil
    ) async {
        let effectiveLock = lockedProjectID ?? self.lockedProjectID
        let sha256 = ContentFingerprint.sha256Hex(data)

        if let dupRecord = findDuplicateRecord(forSHA256: sha256) {
            sourceItems.append(AIIngestionSourceItem(
                displayName: suggestedName,
                pastedImagePNGData: data,
                contentSHA256: sha256,
                state: .skippedDuplicate(dupRecord),
                lockedProjectID: effectiveLock
            ))
            return
        }

        let item = AIIngestionSourceItem(
            displayName: suggestedName,
            pastedImagePNGData: data,
            contentSHA256: sha256,
            state: .queued,
            lockedProjectID: effectiveLock
        )
        sourceItems.append(item)
        await runBoundedBatch([
            PendingIngestJob(
                itemID: item.id,
                payload: .imageData(data: data, fileName: suggestedName),
                lockedProjectID: effectiveLock,
                forcedRoleID: nil
            ),
        ])
    }

    func ingestPastedText(
        _ text: String,
        suggestedName: String = "粘贴文本.txt",
        lockedProjectID: UUID? = nil
    ) async {
        guard let trimmed = text.trimmedNonEmpty else { return }
        let effectiveLock = lockedProjectID ?? self.lockedProjectID
        let rawBytes = Data(trimmed.utf8)
        let sha256 = ContentFingerprint.sha256Hex(rawBytes)

        if let dupRecord = findDuplicateRecord(forSHA256: sha256) {
            sourceItems.append(AIIngestionSourceItem(
                displayName: suggestedName,
                pastedRawText: trimmed,
                contentSHA256: sha256,
                state: .skippedDuplicate(dupRecord),
                lockedProjectID: effectiveLock
            ))
            return
        }

        let item = AIIngestionSourceItem(
            displayName: suggestedName,
            pastedRawText: trimmed,
            contentSHA256: sha256,
            state: .queued,
            lockedProjectID: effectiveLock
        )
        sourceItems.append(item)
        await runBoundedBatch([
            PendingIngestJob(
                itemID: item.id,
                payload: .plainText(text: trimmed, fileName: suggestedName, rawBytes: rawBytes),
                lockedProjectID: effectiveLock,
                forcedRoleID: nil
            ),
        ])
    }

    private enum IngestJobPayload: Sendable {
        case fileURL(URL)
        case imageData(data: Data, fileName: String)
        case plainText(text: String, fileName: String, rawBytes: Data)
        case alreadyPrepared(PreparedIngestDocument)
    }

    private struct PendingIngestJob: Sendable {
        var itemID: UUID
        var payload: IngestJobPayload
        var lockedProjectID: UUID?
        var forcedRoleID: UUID?
    }

    private struct LaneExecutionOutcome: Sendable {
        var itemID: UUID
        var prepared: PreparedIngestDocument?
        var wireResponse: AIWireExtractionResponse?
        var assignedRoleID: UUID?
        var tokenUsage: AITokenUsage?
        var usedOfflineFallback: Bool
        var fallbackReason: String?
        var errorMessage: String?
    }

    private func runBoundedBatch(_ jobs: [PendingIngestJob]) async {
        guard !jobs.isEmpty else { return }

        var nextIndex = 0
        await withTaskGroup(of: LaneExecutionOutcome.self) { group in
            let initialLaunch = min(Self.maxConcurrentLanes, jobs.count)
            while nextIndex < initialLaunch {
                let job = jobs[nextIndex]
                nextIndex += 1
                spawnLaneTask(job: job, into: &group)
            }

            while let outcome = await group.next() {
                applyLaneOutcome(outcome)
                if nextIndex < jobs.count {
                    let nextJob = jobs[nextIndex]
                    nextIndex += 1
                    spawnLaneTask(job: nextJob, into: &group)
                }
            }
        }

        runCrossDocumentSynthesis()
        sortProposals()
    }

    private struct ResolvedLaneConfig: Sendable {
        var role: AIRoleProfile
        var endpoint: AIProviderEndpointConfig?
        var apiKey: String?
    }

    private func resolveLaneConfig(
        for itemID: UUID,
        prepared: PreparedIngestDocument,
        forcedRoleID: UUID?
    ) -> ResolvedLaneConfig {
        let role: AIRoleProfile
        if let forcedRoleID,
           let matched = profileStore.roleProfiles.first(where: { $0.id == forcedRoleID }) {
            role = matched
        } else {
            role = profileStore.roleProfile(for: prepared.detectedKindHint)
        }
        let endpoint = profileStore.resolvedEndpoint(for: role)
        let apiKey = endpoint.flatMap { profileStore.apiKey(for: $0.id) }
        updateItemPreparedAndState(
            itemID,
            prepared: prepared,
            roleID: role.id,
            state: .extractingAI(roleName: role.name)
        )
        return ResolvedLaneConfig(role: role, endpoint: endpoint, apiKey: apiKey)
    }

    private func spawnLaneTask(
        job: PendingIngestJob,
        into group: inout TaskGroup<LaneExecutionOutcome>
    ) {
        updateItemState(job.itemID, to: .parsingLocal)

        let appDataSnapshot = store?.data ?? AppData.empty()
        let auditEntriesSnapshot = store?.auditStore.entries ?? []
        let offlineOnly = useOfflineHeuristicOnly
        let now = nowProvider()
        let cal = calendar
        let client = providerClient

        group.addTask {
            let prepared: PreparedIngestDocument
            do {
                switch job.payload {
                case .fileURL(let url):
                    prepared = try DocumentIngestionService.prepareURL(url)
                case .imageData(let data, let fileName):
                    prepared = try DocumentIngestionService.prepareImageData(
                        data,
                        fileName: fileName,
                        sourceURL: nil,
                        fileDate: now
                    )
                case .plainText(let text, let fileName, let rawBytes):
                    prepared = DocumentIngestionService.preparePlainText(
                        text,
                        fileName: fileName,
                        fileDate: now,
                        rawBytesForHash: rawBytes
                    )
                case .alreadyPrepared(let existing):
                    prepared = existing
                }
            } catch {
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: nil,
                    wireResponse: nil,
                    assignedRoleID: nil,
                    tokenUsage: nil,
                    usedOfflineFallback: false,
                    fallbackReason: nil,
                    errorMessage: error.localizedDescription
                )
            }

            let laneConfig = await self.resolveLaneConfig(
                for: job.itemID,
                prepared: prepared,
                forcedRoleID: job.forcedRoleID
            )
            let role = laneConfig.role
            let endpoint = laneConfig.endpoint
            let referenceDate = prepared.fileCreatedOrModifiedAt ?? now

            if prepared.isStandardLedgerFastPath {
                let fastPathResponse = LocalHeuristicExtractionEngine.extract(
                    from: prepared,
                    referenceDate: referenceDate,
                    calendar: cal
                )
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: prepared,
                    wireResponse: fastPathResponse,
                    assignedRoleID: role.id,
                    tokenUsage: AITokenUsage(),
                    usedOfflineFallback: true,
                    fallbackReason: "已命中 Netlas 标准 16 列台账快通道（零 Token 本地直出 \(fastPathResponse.items.count) 条记录）",
                    errorMessage: nil
                )
            }

            let resolvedModel = role.preferredModelOverride.trimmedNonEmpty
                ?? endpoint?.selectedModel.trimmedNonEmpty
                ?? endpoint?.discoveredModels.first?.trimmedNonEmpty

            if offlineOnly || endpoint == nil || resolvedModel == nil || endpoint?.baseURL.trimmedNonEmpty == nil {
                let heuristic = LocalHeuristicExtractionEngine.extract(
                    from: prepared,
                    referenceDate: referenceDate,
                    calendar: cal
                )
                let reason = offlineOnly
                    ? "已启用纯离线规则模式，由本地启发式引擎完成结构化提取"
                    : "未配置可用 AI 模型端点，已自动切换本地离线规则引擎完成识别"
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: prepared,
                    wireResponse: heuristic,
                    assignedRoleID: role.id,
                    tokenUsage: AITokenUsage(),
                    usedOfflineFallback: true,
                    fallbackReason: reason,
                    errorMessage: nil
                )
            }

            guard let activeEndpoint = endpoint else {
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: prepared,
                    wireResponse: nil,
                    assignedRoleID: role.id,
                    tokenUsage: nil,
                    usedOfflineFallback: false,
                    fallbackReason: nil,
                    errorMessage: AIProviderError.missingModel.localizedDescription
                )
            }

            let apiKey = laneConfig.apiKey
            let toolRuntime = AILocalToolRuntime(
                documents: [prepared],
                appData: appDataSnapshot,
                auditEntries: auditEntriesSnapshot
            )
            let initialContext = toolRuntime.buildSmartInitialContext(
                for: prepared,
                lockedProjectID: job.lockedProjectID
            )
            let effectiveReasoningBudget: AIReasoningBudget = {
                if activeEndpoint.protocolKind == .ollamaNative && activeEndpoint.reasoningBudget == .none {
                    return .none
                }
                return role.defaultReasoningBudget != .none
                    ? role.defaultReasoningBudget
                    : activeEndpoint.reasoningBudget
            }()
            let knownSensitiveTerms: [String] = {
                guard !activeEndpoint.isLoopbackHost && activeEndpoint.privacyMode.requiresPIIRedaction else {
                    return []
                }
                var terms: [String] = []
                for person in appDataSnapshot.persons {
                    if person.kind == .natural, let name = person.name.trimmedNonEmpty, name.count >= 2 {
                        terms.append(name)
                    }
                    if let phone = person.phone.trimmedNonEmpty {
                        terms.append(phone)
                    }
                }
                return terms
            }()

            do {
                let extraction = try await client.extractRawPayload(
                    endpoint: activeEndpoint,
                    apiKey: apiKey,
                    role: role,
                    documents: [prepared],
                    initialContext: initialContext,
                    responseSchemaDescription: AIWireExtractionResponse.schemaDescription,
                    toolRuntime: toolRuntime,
                    payloadType: AIWireExtractionResponse.self,
                    reasoningBudget: effectiveReasoningBudget,
                    knownSensitiveTerms: knownSensitiveTerms
                )
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: prepared,
                    wireResponse: extraction.payload,
                    assignedRoleID: role.id,
                    tokenUsage: extraction.usage,
                    usedOfflineFallback: false,
                    fallbackReason: nil,
                    errorMessage: nil
                )
            } catch let providerError as AIProviderError {
                switch providerError {
                case .networkError, .missingModel, .invalidURL, .probeFailed:
                    let heuristic = LocalHeuristicExtractionEngine.extract(
                        from: prepared,
                        referenceDate: referenceDate,
                        calendar: cal
                    )
                    return LaneExecutionOutcome(
                        itemID: job.itemID,
                        prepared: prepared,
                        wireResponse: heuristic,
                        assignedRoleID: role.id,
                        tokenUsage: AITokenUsage(),
                        usedOfflineFallback: true,
                        fallbackReason: "AI 端点暂不可达（\(providerError.localizedDescription)），已回退本地离线规则引擎识别",
                        errorMessage: nil
                    )
                case .httpError, .invalidResponse, .decodingFailed, .validationRetriesExhausted:
                    return LaneExecutionOutcome(
                        itemID: job.itemID,
                        prepared: prepared,
                        wireResponse: nil,
                        assignedRoleID: role.id,
                        tokenUsage: nil,
                        usedOfflineFallback: false,
                        fallbackReason: nil,
                        errorMessage: providerError.localizedDescription
                    )
                }
            } catch {
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: prepared,
                    wireResponse: nil,
                    assignedRoleID: role.id,
                    tokenUsage: nil,
                    usedOfflineFallback: false,
                    fallbackReason: nil,
                    errorMessage: error.localizedDescription
                )
            }
        }
    }

    private func applyLaneOutcome(_ outcome: LaneExecutionOutcome) {
        guard let idx = sourceItems.firstIndex(where: { $0.id == outcome.itemID }) else { return }

        if let prepared = outcome.prepared {
            sourceItems[idx].prepared = prepared
        }
        if let roleID = outcome.assignedRoleID {
            sourceItems[idx].assignedRoleID = roleID
        }
        if let usage = outcome.tokenUsage {
            sourceItems[idx].tokenUsage = usage
        }
        sourceItems[idx].usedOfflineFallback = outcome.usedOfflineFallback

        if let fallbackReason = outcome.fallbackReason {
            statusBanner = fallbackReason
        }

        if let err = outcome.errorMessage {
            sourceItems[idx].state = .failed(err)
            return
        }

        guard let prepared = sourceItems[idx].prepared,
              let wireResponse = outcome.wireResponse else {
            sourceItems[idx].state = .failed("未产出有效识别结果")
            return
        }

        let roleID = outcome.assignedRoleID ?? profileStore.selectedRoleProfile.id
        let lockedID = sourceItems[idx].lockedProjectID ?? lockedProjectID
        let referenceDate = prepared.fileCreatedOrModifiedAt ?? nowProvider()

        for wireItem in wireResponse.items {
            if let parsed = AIRelativeDateResolver.parseDate(
                wireItem.deliveryDateISO,
                referenceDate: referenceDate,
                calendar: calendar
            ) {
                sourceItems[idx].extractedDeliveryDate = calendar.startOfDay(for: parsed.date)
                sourceItems[idx].extractedDeliveryDateLabel = wireItem.deliveryDateLabel.trimmedNonEmpty
                    ?? (prepared.detectedKindHint == .deliveryReceipt ? "送达回证签收日" : "跨文档签收基准日")
                break
            }
        }

        let built = materializeProposals(
            from: wireResponse,
            prepared: prepared,
            sourceItemID: outcome.itemID,
            assignedRoleID: roleID,
            lockedProjectID: lockedID,
            referenceDate: referenceDate
        )

        proposals.append(contentsOf: built)
        sourceItems[idx].state = .completed(proposalCount: built.count)

        runCrossDocumentSynthesis()
        sortProposals()
    }

    private func updateItemState(_ itemID: UUID, to state: AIIngestionItemState) {
        if let idx = sourceItems.firstIndex(where: { $0.id == itemID }) {
            sourceItems[idx].state = state
        }
    }

    private func updateItemPreparedAndState(
        _ itemID: UUID,
        prepared: PreparedIngestDocument,
        roleID: UUID,
        state: AIIngestionItemState
    ) {
        if let idx = sourceItems.firstIndex(where: { $0.id == itemID }) {
            sourceItems[idx].prepared = prepared
            sourceItems[idx].assignedRoleID = roleID
            sourceItems[idx].state = state
        }
    }

    private func materializeProposals(
        from wire: AIWireExtractionResponse,
        prepared: PreparedIngestDocument,
        sourceItemID: UUID,
        assignedRoleID: UUID,
        lockedProjectID: UUID?,
        referenceDate: Date
    ) -> [AIExtractionProposal] {
        let appData = store?.data ?? AppData.empty()
        let auditEntries = store?.auditStore.entries ?? []
        let role = profileStore.roleProfiles.first(where: { $0.id == assignedRoleID })
            ?? profileStore.selectedRoleProfile
        let allowedEntityTypes = role.allowedEntityTypes
        let allowsProject = allowedEntityTypes.contains(.project)
        let allowsNode = allowedEntityTypes.contains(.node)
        let allowsNodeLink = allowedEntityTypes.contains(.nodeLink)
        let allowsPerson = allowedEntityTypes.contains(.person)

        var effectiveWireItems = wire.items

        if effectiveWireItems.isEmpty,
           let mapping = wire.excelColumnMapping,
           let url = prepared.sourceURL,
           let xlsxData = try? Data(contentsOf: url),
           let expanded = try? DocumentIngestionService.expandExcelRows(xlsxData: xlsxData, mapping: mapping) {
            effectiveWireItems = expanded.prefix(300).map {
                LocalHeuristicExtractionEngine.mapExcelRowToWireItem($0, fileName: prepared.sourceFileName)
            }
        }

        let isMultiItemBatch = effectiveWireItems.count > 1
        var output: [AIExtractionProposal] = []
        output.reserveCapacity(effectiveWireItems.count)

        for (itemIndex, wireItem) in effectiveWireItems.enumerated() {
            let docKind = wireItem.documentKind
                .flatMap { AIDocumentKind(rawValue: $0) }
                ?? prepared.detectedKindHint

            let displayTitle = wireItem.title.trimmedNonEmpty
                ?? (isMultiItemBatch
                    ? "\(prepared.sourceFileName) #\(itemIndex + 1)"
                    : prepared.sourceFileName)

            var partyInputs: [AIEntityResolutionEngine.ExtractedPartyInput] = (wireItem.parties ?? []).compactMap { wp in
                guard let name = wp.name.trimmedNonEmpty else { return nil }
                return AIEntityResolutionEngine.ExtractedPartyInput(
                    extractedName: name,
                    role: wp.role.flatMap(parsePartyRole),
                    side: wp.side.flatMap(parsePartySide),
                    grounding: makeGrounding(
                        sourceID: sourceItemID,
                        prepared: prepared,
                        pageRef: wp.pageRef,
                        quote: wp.quote,
                        confidence: wireItem.confidence
                    )
                )
            }
            for wv in (wireItem.vouchers ?? []) {
                if let cp = wv.counterpartyName.trimmedNonEmpty,
                   !partyInputs.contains(where: { $0.extractedName.lowercased() == cp.lowercased() }) {
                    partyInputs.append(AIEntityResolutionEngine.ExtractedPartyInput(
                        extractedName: cp,
                        grounding: makeGrounding(
                            sourceID: sourceItemID,
                            prepared: prepared,
                            pageRef: wv.pageRef,
                            quote: wv.quote,
                            confidence: wireItem.confidence
                        )
                    ))
                }
            }
            var resolvedParties = AIEntityResolutionEngine.resolveParties(partyInputs, appData: appData)
            if !allowsPerson {
                for idx in resolvedParties.indices {
                    resolvedParties[idx].rememberAsAlias = false
                }
            }

            var caseNumbers: [String] = []
            var seenCN: Set<String> = []
            func appendCN(_ raw: String?) {
                guard let clean = raw.trimmedNonEmpty else { return }
                let norm = AIEntityResolutionEngine.normalizeCaseNumber(clean)
                guard !norm.isEmpty, seenCN.insert(norm).inserted else { return }
                caseNumbers.append(clean)
            }
            appendCN(wireItem.caseNumber)
            for cn in (wireItem.caseNumbers ?? []) { appendCN(cn) }
            if !isMultiItemBatch {
                for cn in prepared.allDetectedCaseNumbers { appendCN(cn) }
            }

            var amounts: [Double] = []
            if let c = wireItem.claimAmount, c.isFinite, c > 0 { amounts.append(c) }
            for wv in (wireItem.vouchers ?? []) where wv.amount.isFinite && wv.amount > 0 {
                amounts.append(wv.amount)
            }
            for wn in (wireItem.nodes ?? []) {
                if let a = wn.amount, a.isFinite, a > 0 { amounts.append(a) }
            }

            let stageHint = wireItem.proceedingStage.map(parseProceedingStage)
            let rankingQuery = AIEntityResolutionEngine.CaseRankingQuery(
                extractedCaseNumbers: caseNumbers,
                extractedPartyNames: partyInputs.map(\.extractedName),
                resolvedParties: resolvedParties,
                extractedAmounts: amounts,
                businessProjectHint: wireItem.businessProject,
                registrationUnitHint: wireItem.registrationUnit,
                courtHint: wireItem.court,
                stageHint: stageHint,
                documentTextHint: isMultiItemBatch ? (wireItem.sourceQuote ?? wireItem.caseSummary) : prepared.combinedText,
                lockedProjectID: lockedProjectID
            )
            let ranking = AIEntityResolutionEngine.rankCases(
                query: rankingQuery,
                appData: appData,
                auditEntries: auditEntries,
                now: nowProvider()
            )

            var proposedNodes: [AIProposedNodeItem] = allowsNode
                ? (wireItem.nodes ?? []).compactMap { wn in
                    materializeNode(
                        from: wn,
                        sourceItemID: sourceItemID,
                        prepared: prepared,
                        referenceDate: referenceDate,
                        defaultConfidence: wireItem.confidence
                    )
                }
                : []

            let proposedVouchers: [AIProposedVoucherItem] = (wireItem.vouchers ?? []).compactMap { wv in
                guard wv.amount.isFinite, wv.amount > 0 else { return nil }
                let issueDate = AIRelativeDateResolver.parseDate(
                    wv.issueDateISO,
                    referenceDate: referenceDate,
                    calendar: calendar
                )?.date
                let kind = wv.kind.flatMap { VoucherKind(rawValue: $0) } ?? .other
                let direction = wv.direction.flatMap(parsePaymentDirection) ?? .receivable
                return AIProposedVoucherItem(
                    isSelected: true,
                    kind: kind,
                    voucherNumber: wv.voucherNumber.trimmedNonEmpty,
                    issueDate: issueDate,
                    amount: wv.amount,
                    taxAmount: wv.taxAmount,
                    direction: direction,
                    counterpartyName: wv.counterpartyName.trimmedNonEmpty ?? resolvedParties.first?.extractedName,
                    countsTowardFulfilled: wv.countsTowardFulfilled ?? (kind != .courtFee),
                    note: wv.note.trimmedNonEmpty,
                    sourceSHA256: prepared.contentSHA256,
                    grounding: makeGrounding(
                        sourceID: sourceItemID,
                        prepared: prepared,
                        pageRef: wv.pageRef,
                        quote: wv.quote,
                        confidence: wireItem.confidence
                    )
                )
            }

            let docSignalText = isMultiItemBatch
                ? [wireItem.title, wireItem.sourceQuote, wireItem.caseSummary, wireItem.extraNote].compactMap { $0 }.joined(separator: "\n")
                : prepared.combinedText
            if allowsNode, case .existingCase(let targetPID) = ranking.targetChoice {
                proposedNodes = AIEntityResolutionEngine.applyNodeMatching(
                    to: proposedNodes,
                    documentText: docSignalText,
                    targetProjectID: targetPID,
                    appData: appData
                )
            }
            if !allowsNodeLink {
                for nIdx in proposedNodes.indices {
                    if case .createFollowUpLinked = proposedNodes[nIdx].mutationStrategy {
                        proposedNodes[nIdx].mutationStrategy = .createNew
                    }
                }
            }

            let hasRescheduleStrategy = proposedNodes.contains {
                if case .rescheduleExisting = $0.mutationStrategy { return true }
                return false
            }
            let (selectedIntent, intentOptions) = buildIntentOptions(
                wireItem: wireItem,
                docKind: docKind,
                hasVouchers: !proposedVouchers.isEmpty,
                hasNodes: !proposedNodes.isEmpty,
                hasNoticeDraft: wireItem.noticeDraft != nil,
                hasRescheduleStrategy: hasRescheduleStrategy
            )

            var effectiveTargetChoice = ranking.targetChoice
            let proposedProject: AIProposedProjectFields?
            if allowsProject {
                proposedProject = buildProposedProjectFields(
                    from: wireItem,
                    displayTitle: displayTitle,
                    caseNumbers: caseNumbers,
                    resolvedParties: resolvedParties,
                    sourceItemID: sourceItemID,
                    prepared: prepared
                )
            } else {
                proposedProject = nil
                if effectiveTargetChoice == .createNewCase {
                    effectiveTargetChoice = .needsUserSelection
                }
            }

            let proposedProceeding: CaseProceeding? = {
                guard allowsProject, let stage = stageHint else { return nil }
                return CaseProceeding(
                    stage: stage,
                    caseNumber: caseNumbers.first,
                    court: wireItem.court.trimmedNonEmpty,
                    filingDate: AIRelativeDateResolver.parseDate(wireItem.proceedingFilingDateISO, referenceDate: referenceDate, calendar: calendar)?.date,
                    closedDate: AIRelativeDateResolver.parseDate(wireItem.proceedingClosedDateISO, referenceDate: referenceDate, calendar: calendar)?.date,
                    closureMethod: wireItem.proceedingClosureMethod.flatMap { ClosureMethod(rawValue: $0) ?? ClosureMethod.infer(from: $0) },
                    note: wireItem.extraNote.trimmedNonEmpty
                )
            }()

            let noticeDraft = wireItem.noticeDraft.map { wd in
                AINoticeDraft(
                    title: wd.title,
                    recipientSuggestion: wd.recipientSuggestion.trimmedNonEmpty,
                    body: wd.body,
                    grounding: makeGrounding(
                        sourceID: sourceItemID,
                        prepared: prepared,
                        pageRef: wireItem.pageRef,
                        quote: wd.quote,
                        confidence: wireItem.confidence
                    )
                )
            }

            var proposal = AIExtractionProposal(
                sourceItemIDs: [sourceItemID],
                sourceDisplayTitle: displayTitle,
                documentKind: docKind,
                assignedRoleID: assignedRoleID,
                isSelected: true,
                intentOptions: intentOptions,
                selectedIntent: selectedIntent,
                caseCandidates: ranking.candidates,
                targetChoice: effectiveTargetChoice,
                proposedProject: proposedProject,
                proposedProceeding: proposedProceeding,
                parties: resolvedParties,
                proposedNodes: proposedNodes,
                proposedLinks: [],
                proposedVouchers: proposedVouchers,
                fieldConflicts: [],
                noticeDraft: noticeDraft,
                duplicateAuditWarning: nil,
                confidence: parseConfidence(wireItem.confidence)
            )

            if case .existingCase(let targetPID) = proposal.targetChoice {
                proposal.duplicateAuditWarning = AIEntityResolutionEngine.detectSemanticDuplicateWarning(
                    for: proposal,
                    targetProjectID: targetPID,
                    appData: appData,
                    auditEntries: auditEntries,
                    calendar: calendar
                )
            }

            output.append(proposal)
        }

        return output
    }

    private func materializeNode(
        from wn: AIWireNode,
        sourceItemID: UUID,
        prepared: PreparedIngestDocument,
        referenceDate: Date,
        defaultConfidence: String?
    ) -> AIProposedNodeItem? {
        guard let cleanTitle = wn.title.trimmedNonEmpty else { return nil }
        let sourceFileName = prepared.sourceFileName

        let kind = wn.kind.flatMap { NodeKind(rawValue: $0) } ?? .milestone
        let status = wn.status.flatMap { NodeStatus(rawValue: $0) } ?? .notStarted
        var deadlineKind = wn.deadlineKind.flatMap { DeadlineKind(rawValue: $0) } ?? .planned
        var notes = wn.notes.trimmedNonEmpty
        var start: Date? = AIRelativeDateResolver.parseDate(wn.startDateISO, referenceDate: referenceDate, calendar: calendar)?.date
        var end: Date? = nil
        var includesTime = wn.includesTime ?? false
        var statutorySpec: StatutoryTriggerSpec? = nil
        var anchorCandidates: [AIDateAnchorCandidate] = []
        var selectedAnchorID: UUID? = nil
        var fuzzyExpr = wn.relativeDatePhrase.trimmedNonEmpty
        var reminders: [ReminderRule] = []

        if let trigger = wn.statutoryTrigger, trigger.periodDays > 0 {
            deadlineKind = .statutory
            let anchorDate = AIRelativeDateResolver.parseDate(
                trigger.anchorDateISO,
                referenceDate: referenceDate,
                calendar: calendar
            ).map { calendar.startOfDay(for: $0.date) }

            let spec = StatutoryTriggerSpec(
                triggerEvent: trigger.triggerEvent.trimmedNonEmpty ?? cleanTitle,
                anchorDate: anchorDate,
                periodDays: trigger.periodDays,
                excludeAnchorDay: trigger.excludeAnchorDay ?? true,
                rollWeekendEndToWorkday: trigger.rollWeekendEndToWorkday ?? true,
                statutoryBasis: trigger.statutoryBasis.trimmedNonEmpty
            )
            statutorySpec = spec

            if let anchorDate {
                let candidate = AIDateAnchorCandidate(
                    label: "\(spec.triggerEvent)起算日",
                    date: anchorDate,
                    sourceDocumentName: sourceFileName,
                    isRecommended: true
                )
                anchorCandidates.append(candidate)
                selectedAnchorID = candidate.id
            }

            let computed = StatutoryDeadlineCalculator.compute(spec: spec, calendar: calendar)
            if let deadline = computed.deadline {
                end = deadline
                start = start.map { min($0, deadline) } ?? deadline
                reminders = StatutoryDeadlineCalculator.safetyReminderRules(for: cleanTitle)
            } else {
                end = nil
            }
            notes = appendUniqueNote(notes, computed.explanation)
        } else {
            if let parsedEnd = AIRelativeDateResolver.parseDate(wn.endDateISO, referenceDate: referenceDate, calendar: calendar) {
                end = parsedEnd.date
                includesTime = includesTime || parsedEnd.includesTime
                start = start.map { min($0, parsedEnd.date) } ?? parsedEnd.date
            } else if let phrase = fuzzyExpr,
                      let resolved = AIRelativeDateResolver.resolveRelativePhrase(phrase, relativeTo: referenceDate, calendar: calendar) {
                end = resolved
                start = start.map { min($0, resolved) } ?? resolved
                let refYMD = XlsxReader.formatDateYMD(referenceDate)
                let resYMD = XlsxReader.formatDateYMD(resolved)
                notes = appendUniqueNote(notes, "相对时间「\(phrase)」按参考日 \(refYMD) 解析为 \(resYMD)")
            }

            if fuzzyExpr == nil, let rawEnd = wn.endDateISO.trimmedNonEmpty,
               let extractedPhrase = AIRelativeDateResolver.extractRelativePhrase(from: rawEnd) {
                fuzzyExpr = extractedPhrase
            }

            if deadlineKind == .statutory && end != nil {
                reminders = StatutoryDeadlineCalculator.safetyReminderRules(for: cleanTitle)
            }
        }

        return AIProposedNodeItem(
            isSelected: true,
            title: cleanTitle,
            kind: kind,
            status: status,
            start: start,
            end: end,
            includesTime: includesTime,
            deadlineKind: deadlineKind,
            scopeSummary: wn.scopeSummary.trimmedNonEmpty,
            notes: notes,
            amount: wn.amount.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil },
            paymentDirection: wn.paymentDirection.flatMap(parsePaymentDirection),
            checklistTitles: (wn.checklistTitles ?? []).compactMap(\.trimmedNonEmpty),
            reminders: reminders,
            mutationStrategy: .createNew,
            statutorySpec: statutorySpec,
            dateAnchorCandidates: anchorCandidates,
            selectedDateAnchorID: selectedAnchorID,
            fuzzyTimeExpression: fuzzyExpr,
            grounding: makeGrounding(
                sourceID: sourceItemID,
                prepared: prepared,
                pageRef: wn.pageRef,
                quote: wn.quote,
                confidence: defaultConfidence
            )
        )
    }

    private func buildIntentOptions(
        wireItem: AIWireExtractedItem,
        docKind: AIDocumentKind,
        hasVouchers: Bool,
        hasNodes: Bool,
        hasNoticeDraft: Bool,
        hasRescheduleStrategy: Bool
    ) -> (AIProposalIntentKind, [AIIntentOption]) {
        var recommended: AIProposalIntentKind
        if let raw = wireItem.recommendedIntent.trimmedNonEmpty,
           let parsed = AIProposalIntentKind(rawValue: raw) {
            recommended = parsed
        } else {
            switch docKind {
            case .invoiceOrReceipt, .erpScreenshot:
                recommended = hasVouchers ? .recordFulfilledVoucher : .createPaymentTodoNode
            case .courtSummons:
                recommended = hasRescheduleStrategy ? .rescheduleExistingNode : .createOrUpdateCaseAndNodes
            case .deliveryReceipt:
                recommended = hasNodes ? .createOrUpdateCaseAndNodes : .attachArchiveOnly
            case .chatScreenshot:
                recommended = hasNodes ? .createPaymentTodoNode : (hasNoticeDraft ? .draftNoticeOnly : .attachArchiveOnly)
            case .courtRulingOrJudgment, .pleadingOrEvidence, .excelLedger, .generalNotice:
                recommended = .createOrUpdateCaseAndNodes
            }
        }

        if hasRescheduleStrategy && recommended == .createOrUpdateCaseAndNodes {
            recommended = .rescheduleExistingNode
        }

        var options: [AIIntentOption] = []
        var seen: Set<AIProposalIntentKind> = []

        func addOption(_ kind: AIProposalIntentKind, title: String? = nil, subtitle: String, conf: AIConfidenceLevel = .medium) {
            guard seen.insert(kind).inserted else { return }
            options.append(AIIntentOption(
                id: kind,
                title: title ?? kind.label,
                subtitle: subtitle,
                isRecommended: kind == recommended,
                confidence: kind == recommended ? max(conf, .medium) : conf
            ))
        }

        for alt in (wireItem.intentAlternatives ?? []) {
            if let kind = AIProposalIntentKind(rawValue: alt.id) {
                addOption(
                    kind,
                    title: alt.title.trimmedNonEmpty,
                    subtitle: alt.subtitle.trimmedNonEmpty ?? defaultIntentSubtitle(for: kind),
                    conf: parseConfidence(alt.confidence)
                )
            }
        }

        addOption(recommended, subtitle: defaultIntentSubtitle(for: recommended))

        switch docKind {
        case .invoiceOrReceipt, .erpScreenshot:
            addOption(.recordFulfilledVoucher, subtitle: "计入案件财务票据并累加已履行金额")
            addOption(.createPaymentTodoNode, subtitle: "仅创建待付款/审批提醒节点，不计入已履行金额")
            addOption(.attachArchiveOnly, subtitle: "仅保存原件/截图附件留痕，不改财务台账")
        case .courtSummons:
            addOption(.rescheduleExistingNode, subtitle: "直接更新已有开庭/程序节点排期并附加通知")
            addOption(.createOrUpdateCaseAndNodes, subtitle: "新建程序节点或建档案件")
            addOption(.attachArchiveOnly, subtitle: "仅归档传票原件")
        case .courtRulingOrJudgment:
            addOption(.createOrUpdateCaseAndNodes, subtitle: "同步案件信息并生成法定期限节点与四级闹钟")
            addOption(.appendProceedingStage, subtitle: "为既有案件追加新审级历程与案号")
            addOption(.attachArchiveOnly, subtitle: "仅归档裁判文书")
        case .deliveryReceipt:
            addOption(.attachArchiveOnly, subtitle: "归档送达回证并向同案法定死线提供起算基准日")
            addOption(.createOrUpdateCaseAndNodes, subtitle: "归档并补充关联案件节点")
        case .chatScreenshot, .generalNotice:
            addOption(.createPaymentTodoNode, subtitle: "提取付款/催办承诺为待办节点")
            addOption(.createOrUpdateCaseAndNodes, subtitle: "写入案件待办节点与备注")
            addOption(.draftNoticeOnly, subtitle: "仅生成对外告知/内部汇报草稿，不修改案件数据")
            addOption(.attachArchiveOnly, subtitle: "仅归档沟通截图留痕")
        case .pleadingOrEvidence, .excelLedger:
            addOption(.createOrUpdateCaseAndNodes, subtitle: "建档或补全案件主体、标的与节点")
            addOption(.appendProceedingStage, subtitle: "作为既有案件的新增程序阶段挂接")
            addOption(.attachArchiveOnly, subtitle: "仅作为证据/材料归档")
        }

        for idx in options.indices {
            options[idx].isRecommended = (options[idx].id == recommended)
        }
        return (recommended, options)
    }

    private func defaultIntentSubtitle(for intent: AIProposalIntentKind) -> String {
        switch intent {
        case .createOrUpdateCaseAndNodes: return "建档/补全案件元数据并写入时间轴节点"
        case .recordFulfilledVoucher: return "登记为结构化财务票据并计入已履行金额"
        case .createPaymentTodoNode: return "创建待办付款/收款提醒节点，暂不计入已履行"
        case .rescheduleExistingNode: return "原地更新既有未完成节点的排期并附加依据"
        case .appendProceedingStage: return "向既有案件追加新审级程序记录"
        case .attachArchiveOnly: return "仅归档原件/截图附件留痕"
        case .draftNoticeOnly: return "仅生成告知函或汇报纪要草稿，不写库"
        }
    }

    private func buildProposedProjectFields(
        from wireItem: AIWireExtractedItem,
        displayTitle: String,
        caseNumbers: [String],
        resolvedParties: [AIPartyResolutionItem],
        sourceItemID: UUID,
        prepared: PreparedIngestDocument
    ) -> AIProposedProjectFields? {
        let name = wireItem.caseName.trimmedNonEmpty
            ?? (resolvedParties.count >= 2 ? "\(resolvedParties[0].extractedName)诉\(resolvedParties[1].extractedName)" : nil)
            ?? caseNumbers.first.map { "案件 \($0)" }
            ?? displayTitle
        return AIProposedProjectFields(
            name: name,
            color: .blue,
            caseNumber: caseNumbers.first,
            court: wireItem.court.trimmedNonEmpty,
            causeOfAction: wireItem.causeOfAction.trimmedNonEmpty,
            caseSummary: wireItem.caseSummary.trimmedNonEmpty,
            businessProject: wireItem.businessProject.trimmedNonEmpty,
            registrationUnit: wireItem.registrationUnit.trimmedNonEmpty,
            claimAmount: wireItem.claimAmount.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil },
            frozenAmount: wireItem.frozenAmount.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil },
            direction: wireItem.direction.flatMap(parsePaymentDirection),
            riskHighlights: (wireItem.riskHighlights ?? []).compactMap(\.trimmedNonEmpty),
            extraNote: wireItem.extraNote.trimmedNonEmpty,
            grounding: makeGrounding(
                sourceID: sourceItemID,
                prepared: prepared,
                pageRef: wireItem.pageRef,
                quote: wireItem.sourceQuote,
                confidence: wireItem.confidence
            )
        )
    }

    func runCrossDocumentSynthesis() {
        guard proposals.count >= 2 else { return }

        synthesizeCrossDocumentDateAnchors()
        synthesizeCrossDocumentAmountConflicts()
    }

    private func synthesizeCrossDocumentDateAnchors() {
        struct DeliveryAnchorInfo {
            var proposalID: UUID
            var date: Date
            var label: String
            var docName: String
        }

        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var anchorProviders: [DeliveryAnchorInfo] = []

        for proposal in proposals {
            let relatedSources = proposal.sourceItemIDs.compactMap { sourceByID[$0] }
            let primarySource = relatedSources.first
            let sourceText = relatedSources.compactMap { $0.prepared?.combinedText }.joined(separator: "\n")
            let isDeliveryLike = proposal.documentKind == .deliveryReceipt
                || primarySource?.extractedDeliveryDate != nil
                || ["送达回证", "签收日期", "EMS", "电子送达确认", "邮寄送达", "已签收"].contains {
                    proposal.sourceDisplayTitle.contains($0) || sourceText.contains($0)
                }
            guard isDeliveryLike else { continue }

            var resolvedDate: Date? = primarySource?.extractedDeliveryDate
            let label = primarySource?.extractedDeliveryDateLabel
                ?? (proposal.sourceDisplayTitle.contains("EMS") || sourceText.contains("EMS") ? "EMS 送达签收日" : "送达回证签收日")

            if resolvedDate == nil {
                for node in proposal.proposedNodes {
                    if let d = node.resolvedDates(calendar: calendar)?.end {
                        resolvedDate = calendar.startOfDay(for: d)
                        break
                    }
                }
            }
            if resolvedDate == nil, let voucherDate = proposal.proposedVouchers.first?.issueDate {
                resolvedDate = calendar.startOfDay(for: voucherDate)
            }
            if resolvedDate == nil, let prepared = primarySource?.prepared {
                let refDate = prepared.fileCreatedOrModifiedAt ?? nowProvider()
                for rawDate in prepared.pages.flatMap(\.detectedDates) {
                    if let parsed = AIRelativeDateResolver.parseDate(rawDate, referenceDate: refDate, calendar: calendar) {
                        resolvedDate = calendar.startOfDay(for: parsed.date)
                        break
                    }
                }
            }

            if let anchorDate = resolvedDate {
                anchorProviders.append(DeliveryAnchorInfo(
                    proposalID: proposal.id,
                    date: anchorDate,
                    label: label,
                    docName: proposal.sourceDisplayTitle
                ))
            }
        }

        guard !anchorProviders.isEmpty else { return }

        for idx in proposals.indices {
            guard proposals[idx].proposedNodes.contains(where: { $0.statutorySpec != nil || $0.deadlineKind == .statutory }) else {
                continue
            }

            for provider in anchorProviders where provider.proposalID != proposals[idx].id {
                guard let providerProposal = proposals.first(where: { $0.id == provider.proposalID }),
                      proposalsShareCluster(proposals[idx], providerProposal) else {
                    continue
                }

                for nIdx in proposals[idx].proposedNodes.indices {
                    guard proposals[idx].proposedNodes[nIdx].statutorySpec != nil else { continue }

                    let candidateID: UUID
                    if let existing = proposals[idx].proposedNodes[nIdx].dateAnchorCandidates.first(where: {
                        $0.sourceDocumentName == provider.docName && calendar.isDate($0.date, inSameDayAs: provider.date)
                    }) {
                        candidateID = existing.id
                    } else {
                        for cIdx in proposals[idx].proposedNodes[nIdx].dateAnchorCandidates.indices {
                            proposals[idx].proposedNodes[nIdx].dateAnchorCandidates[cIdx].isRecommended = false
                        }
                        let newCandidate = AIDateAnchorCandidate(
                            label: "\(provider.label)（来自 \(provider.docName)）",
                            date: provider.date,
                            sourceDocumentName: provider.docName,
                            isRecommended: true
                        )
                        proposals[idx].proposedNodes[nIdx].dateAnchorCandidates.append(newCandidate)
                        candidateID = newCandidate.id
                    }

                    if proposals[idx].proposedNodes[nIdx].statutorySpec?.anchorDate == nil
                        && proposals[idx].proposedNodes[nIdx].selectedDateAnchorID == nil {
                        proposals[idx].proposedNodes[nIdx].selectedDateAnchorID = candidateID
                        proposals[idx].proposedNodes[nIdx].statutorySpec?.anchorDate = provider.date
                        if let spec = proposals[idx].proposedNodes[nIdx].statutorySpec {
                            let computed = StatutoryDeadlineCalculator.compute(spec: spec, calendar: calendar)
                            if let deadline = computed.deadline {
                                proposals[idx].proposedNodes[nIdx].end = deadline
                                let existingStart = proposals[idx].proposedNodes[nIdx].start
                                proposals[idx].proposedNodes[nIdx].start = existingStart.map { min($0, deadline) } ?? deadline
                                if proposals[idx].proposedNodes[nIdx].reminders.isEmpty {
                                    proposals[idx].proposedNodes[nIdx].reminders = StatutoryDeadlineCalculator.safetyReminderRules(
                                        for: proposals[idx].proposedNodes[nIdx].title
                                    )
                                }
                                proposals[idx].proposedNodes[nIdx].notes = appendUniqueNote(
                                    proposals[idx].proposedNodes[nIdx].notes,
                                    "跨文档锚点合成：\(computed.explanation)"
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private func synthesizeCrossDocumentAmountConflicts() {
        for i in proposals.indices {
            guard let primaryVoucher = proposals[i].proposedVouchers.first(where: { $0.isSelected && $0.amount > 0 }) else {
                continue
            }
            let voucherAmount = primaryVoucher.amount
            let primaryVoucherNum = primaryVoucher.voucherNumber.trimmedNonEmpty?.lowercased()
            let sourcesA = Set(proposals[i].sourceItemIDs)
            var activePairs: [(paid: Double, full: Double)] = []

            for j in proposals.indices where j != i {
                let sourcesB = Set(proposals[j].sourceItemIDs)
                if !sourcesA.isEmpty && !sourcesB.isEmpty && !sourcesA.isDisjoint(with: sourcesB) {
                    continue
                }
                guard proposalsShareCluster(proposals[i], proposals[j]) else { continue }

                guard let peerSignal = extractConflictingPaymentSignal(
                    from: proposals[j],
                    comparedToVoucherAmount: voucherAmount,
                    primaryVoucherNumber: primaryVoucherNum
                ) else {
                    continue
                }

                let paidAmount = peerSignal.paidAmount
                let diff = voucherAmount - paidAmount
                guard diff > 1.0 else { continue }
                activePairs.append((paid: paidAmount, full: voucherAmount))

                let alreadyExists = proposals[i].fieldConflicts.contains { conflict in
                    conflict.fieldTitle == "核销金额冲突"
                        && conflict.options.contains(where: { abs(($0.resolvedAmount ?? -1) - paidAmount) < 0.01 })
                        && conflict.options.contains(where: { abs(($0.resolvedAmount ?? -1) - voucherAmount) < 0.01 })
                }
                if alreadyExists { continue }

                let paidStr = AIEntityResolutionEngine.formatCurrency(paidAmount)
                let diffStr = AIEntityResolutionEngine.formatCurrency(diff)
                let fullStr = AIEntityResolutionEngine.formatCurrency(voucherAmount)

                let dueDateHint: String = peerSignal.remainderDueDate.map {
                    "（到期日 \(XlsxReader.formatDateYMD($0))）"
                } ?? ""

                let splitOption = AIFieldConflictOption(
                    label: "按实付 ¥\(paidStr) 入账 + 生成 ¥\(diffStr) 尾款待办",
                    resolvedAmount: paidAmount,
                    resolvedDate: peerSignal.remainderDueDate,
                    followUpTodoAmount: diff,
                    sourceDescription: "结合「\(proposals[j].sourceDisplayTitle)」实付金额与「\(proposals[i].sourceDisplayTitle)」票面差额\(dueDateHint)"
                )
                let fullOption = AIFieldConflictOption(
                    label: "按票面 ¥\(fullStr) 全额入账",
                    resolvedAmount: voucherAmount,
                    resolvedDate: nil,
                    followUpTodoAmount: nil,
                    sourceDescription: "以「\(proposals[i].sourceDisplayTitle)」票面金额为准全额核销"
                )

                let conflict = AIFieldConflict(
                    fieldTitle: "核销金额冲突",
                    reason: "「\(proposals[i].sourceDisplayTitle)」票面 ¥\(fullStr) 与「\(proposals[j].sourceDisplayTitle)」实付 ¥\(paidStr) 相差 ¥\(diffStr)，请选择核销方案",
                    options: [splitOption, fullOption],
                    selectedOptionID: nil
                )
                proposals[i].fieldConflicts.append(conflict)
            }

            proposals[i].fieldConflicts.removeAll { conflict in
                guard conflict.fieldTitle == "核销金额冲突", !conflict.isResolved else { return false }
                return !activePairs.contains { pair in
                    conflict.options.contains(where: { abs(($0.resolvedAmount ?? -1) - pair.paid) < 0.01 })
                        && conflict.options.contains(where: { abs(($0.resolvedAmount ?? -1) - pair.full) < 0.01 })
                }
            }
        }
    }

    private struct ConflictingPaymentSignal {
        var paidAmount: Double
        var remainderDueDate: Date?
    }

    private func extractConflictingPaymentSignal(
        from peer: AIExtractionProposal,
        comparedToVoucherAmount voucherAmount: Double,
        primaryVoucherNumber: String?
    ) -> ConflictingPaymentSignal? {
        if let peerVoucher = peer.proposedVouchers.first(where: { v in
            guard v.isSelected && v.amount > 0 && v.amount < voucherAmount - 1.0 else { return false }
            if let numA = primaryVoucherNumber,
               let numB = v.voucherNumber.trimmedNonEmpty?.lowercased(),
               numA != numB {
                return false
            }
            return true
        }) {
            let diff = voucherAmount - peerVoucher.amount
            let dueDate = findRemainderDueDate(in: peer, targetRemainder: diff)
            return ConflictingPaymentSignal(paidAmount: peerVoucher.amount, remainderDueDate: dueDate)
        }

        let amountNodes = peer.proposedNodes.compactMap { node -> (node: AIProposedNodeItem, amount: Double)? in
            guard let amt = node.amount, amt > 0 else { return nil }
            return (node, amt)
        }

        if !amountNodes.isEmpty {
            for a in amountNodes {
                for b in amountNodes where a.node.id != b.node.id {
                    if abs((a.amount + b.amount) - voucherAmount) < 1.0 {
                        let aLooksLikeRemainder = looksLikeRemainderNode(a.node)
                        let bLooksLikeRemainder = looksLikeRemainderNode(b.node)
                        let paidNode: (node: AIProposedNodeItem, amount: Double)
                        let remNode: (node: AIProposedNodeItem, amount: Double)
                        if bLooksLikeRemainder && !aLooksLikeRemainder {
                            paidNode = a
                            remNode = b
                        } else if aLooksLikeRemainder && !bLooksLikeRemainder {
                            paidNode = b
                            remNode = a
                        } else {
                            paidNode = a.amount >= b.amount ? a : b
                            remNode = a.amount >= b.amount ? b : a
                        }
                        return ConflictingPaymentSignal(
                            paidAmount: paidNode.amount,
                            remainderDueDate: remNode.node.resolvedDates(calendar: calendar)?.end
                        )
                    }
                }
            }

            if let paidCandidate = amountNodes
                .filter({ !looksLikeRemainderNode($0.node) && $0.amount < voucherAmount - 1.0 })
                .max(by: { $0.amount < $1.amount }) {
                let diff = voucherAmount - paidCandidate.amount
                let dueDate = findRemainderDueDate(in: peer, targetRemainder: diff)
                return ConflictingPaymentSignal(paidAmount: paidCandidate.amount, remainderDueDate: dueDate)
            }

            if let remNode = amountNodes.first(where: { looksLikeRemainderNode($0.node) && $0.amount < voucherAmount - 1.0 }) {
                let impliedPaid = voucherAmount - remNode.amount
                if impliedPaid > 1.0 {
                    return ConflictingPaymentSignal(
                        paidAmount: impliedPaid,
                        remainderDueDate: remNode.node.resolvedDates(calendar: calendar)?.end
                    )
                }
            }
        }

        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let peerText = peer.sourceItemIDs.compactMap { sourceByID[$0]?.prepared?.combinedText }.joined(separator: "\n")
        if !peerText.isEmpty {
            for prefix in ["先付", "实付", "已付", "先转", "已转"] {
                if let range = peerText.range(of: prefix) {
                    let slice = String(peerText[range.upperBound...].prefix(18))
                    if let amt = parseLeadingAmount(slice), amt > 0, amt < voucherAmount - 1.0 {
                        let diff = voucherAmount - amt
                        let dueDate = findRemainderDueDate(in: peer, targetRemainder: diff)
                            ?? AIRelativeDateResolver.extractRelativePhrase(from: peerText).flatMap {
                                AIRelativeDateResolver.resolveRelativePhrase($0, relativeTo: nowProvider(), calendar: calendar)
                            }
                        return ConflictingPaymentSignal(paidAmount: amt, remainderDueDate: dueDate)
                    }
                }
            }
        }

        return nil
    }

    private func findRemainderDueDate(in peer: AIExtractionProposal, targetRemainder: Double) -> Date? {
        if let exact = peer.proposedNodes.first(where: {
            guard let amt = $0.amount else { return false }
            return abs(amt - targetRemainder) < max(1.0, targetRemainder * 0.02)
        }), let d = exact.resolvedDates(calendar: calendar)?.end {
            return d
        }
        if let rem = peer.proposedNodes.first(where: { looksLikeRemainderNode($0) }),
           let d = rem.resolvedDates(calendar: calendar)?.end {
            return d
        }
        if let fuzzy = peer.proposedNodes.first(where: { $0.fuzzyTimeExpression != nil }),
           let d = fuzzy.resolvedDates(calendar: calendar)?.end {
            return d
        }
        return peer.proposedNodes.compactMap { $0.resolvedDates(calendar: calendar)?.end }.last
    }

    private func looksLikeRemainderNode(_ node: AIProposedNodeItem) -> Bool {
        let text = "\(node.title) \(node.notes ?? "")"
        return ["尾款", "余款", "余", "结清", "剩余", "差额"].contains { text.contains($0) }
    }

    private func parseLeadingAmount(_ slice: String) -> Double? {
        let ns = slice as NSString
        guard let regex = try? NSRegularExpression(pattern: #"^\s*[¥￥]?\s*\d[\d,]*(?:\.\d{1,2})?\s*(?:万元|万|元)?"#),
              let m = regex.firstMatch(in: slice, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return AIRelativeDateResolver.parseAmountString(ns.substring(with: m.range))
    }

    private func proposalsShareCluster(_ lhs: AIExtractionProposal, _ rhs: AIExtractionProposal) -> Bool {
        if case .existingCase(let pidA) = lhs.targetChoice,
           case .existingCase(let pidB) = rhs.targetChoice {
            return pidA == pidB
        }

        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let lockA = lhs.sourceItemIDs.compactMap { sourceByID[$0]?.lockedProjectID }.first
        let lockB = rhs.sourceItemIDs.compactMap { sourceByID[$0]?.lockedProjectID }.first
        if let lockA, let lockB, lockA == lockB {
            return true
        }

        let docketsA = normalizedDockets(for: lhs, sourceByID: sourceByID)
        let docketsB = normalizedDockets(for: rhs, sourceByID: sourceByID)
        if !docketsA.isEmpty && !docketsA.isDisjoint(with: docketsB) {
            return true
        }

        let personIDsA = Set(lhs.parties.compactMap(\.matchedPersonID))
        let personIDsB = Set(rhs.parties.compactMap(\.matchedPersonID))
        if !personIDsA.isEmpty && !personIDsA.isDisjoint(with: personIDsB) {
            return true
        }

        let namesA = partyAndCounterpartyNames(for: lhs)
        let namesB = partyAndCounterpartyNames(for: rhs)
        for na in namesA {
            for nb in namesB {
                if na.lowercased() == nb.lowercased()
                    || AIEntityResolutionEngine.isCJKAbbreviationSubsequence(short: na, full: nb)
                    || AIEntityResolutionEngine.isCJKAbbreviationSubsequence(short: nb, full: na) {
                    return true
                }
            }
        }

        if let topA = lhs.caseCandidates.first, let topB = rhs.caseCandidates.first,
           topA.id == topB.id, topA.score >= 40, topB.score >= 40 {
            return true
        }

        return false
    }

    private func normalizedDockets(
        for proposal: AIExtractionProposal,
        sourceByID: [UUID: AIIngestionSourceItem]
    ) -> Set<String> {
        var result: Set<String> = []
        if let cn = proposal.proposedProject?.caseNumber {
            let norm = AIEntityResolutionEngine.normalizeCaseNumber(cn)
            if !norm.isEmpty { result.insert(norm) }
        }
        if let cn = proposal.proposedProceeding?.caseNumber {
            let norm = AIEntityResolutionEngine.normalizeCaseNumber(cn)
            if !norm.isEmpty { result.insert(norm) }
        }
        for sid in proposal.sourceItemIDs {
            if let doc = sourceByID[sid]?.prepared {
                for cn in doc.allDetectedCaseNumbers {
                    let norm = AIEntityResolutionEngine.normalizeCaseNumber(cn)
                    if !norm.isEmpty { result.insert(norm) }
                }
            }
        }
        return result
    }

    private func partyAndCounterpartyNames(for proposal: AIExtractionProposal) -> [String] {
        var names: [String] = []
        for p in proposal.parties {
            if let n = p.extractedName.trimmedNonEmpty { names.append(n) }
        }
        for v in proposal.proposedVouchers {
            if let cp = v.counterpartyName.trimmedNonEmpty { names.append(cp) }
        }
        return names
    }

    func selectIntent(_ intent: AIProposalIntentKind, for proposalID: UUID) {
        guard let idx = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        proposals[idx].selectedIntent = intent
        if !proposals[idx].intentOptions.contains(where: { $0.id == intent }) {
            proposals[idx].intentOptions.append(AIIntentOption(
                id: intent,
                title: intent.label,
                subtitle: defaultIntentSubtitle(for: intent),
                isRecommended: false,
                confidence: .medium
            ))
        }

        if intent == .createPaymentTodoNode && proposals[idx].proposedNodes.isEmpty,
           let firstVoucher = proposals[idx].proposedVouchers.first {
            let dueDate = firstVoucher.issueDate ?? calendar.startOfDay(for: nowProvider())
            proposals[idx].proposedNodes.append(AIProposedNodeItem(
                title: "待付款/收款跟进（\(firstVoucher.counterpartyName ?? proposals[idx].sourceDisplayTitle)）",
                kind: .task,
                status: .notStarted,
                start: dueDate,
                end: dueDate,
                includesTime: false,
                deadlineKind: .planned,
                notes: firstVoucher.note,
                amount: firstVoucher.amount,
                paymentDirection: firstVoucher.direction
            ))
        }

        if intent == .recordFulfilledVoucher {
            for vIdx in proposals[idx].proposedVouchers.indices {
                proposals[idx].proposedVouchers[vIdx].isSelected = true
                proposals[idx].proposedVouchers[vIdx].countsTowardFulfilled = true
            }
        }

        if intent == .rescheduleExistingNode,
           case .existingCase(let pid) = proposals[idx].targetChoice,
           let store {
            let docText = combinedSourceText(for: proposals[idx])
            proposals[idx].proposedNodes = AIEntityResolutionEngine.applyNodeMatching(
                to: proposals[idx].proposedNodes,
                documentText: docText,
                targetProjectID: pid,
                appData: store.data
            )
        }

        refreshDuplicateWarning(at: idx)
        sortProposals()
    }

    func selectTargetCase(_ choice: AICaseTargetChoice, for proposalID: UUID) {
        guard let idx = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        proposals[idx].targetChoice = choice

        switch choice {
        case .existingCase(let projectID):
            if let store {
                let docText = combinedSourceText(for: proposals[idx])
                proposals[idx].proposedNodes = AIEntityResolutionEngine.applyNodeMatching(
                    to: proposals[idx].proposedNodes,
                    documentText: docText,
                    targetProjectID: projectID,
                    appData: store.data
                )
                proposals[idx].duplicateAuditWarning = AIEntityResolutionEngine.detectSemanticDuplicateWarning(
                    for: proposals[idx],
                    targetProjectID: projectID,
                    appData: store.data,
                    auditEntries: store.auditStore.entries,
                    calendar: calendar
                )
            }
        case .createNewCase:
            for nIdx in proposals[idx].proposedNodes.indices {
                proposals[idx].proposedNodes[nIdx].mutationStrategy = .createNew
            }
            if proposals[idx].proposedProject == nil {
                proposals[idx].proposedProject = AIProposedProjectFields(name: proposals[idx].sourceDisplayTitle)
            }
            proposals[idx].duplicateAuditWarning = nil
        case .needsUserSelection:
            proposals[idx].duplicateAuditWarning = nil
        }

        runCrossDocumentSynthesis()
        sortProposals()
    }

    func toggleRememberAlias(_ remember: Bool, partyItemID: UUID, in proposalID: UUID) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let partyIdx = proposals[pIdx].parties.firstIndex(where: { $0.id == partyItemID }) else {
            return
        }
        proposals[pIdx].parties[partyIdx].rememberAsAlias = remember
        if remember && proposals[pIdx].parties[partyIdx].rawAliasInDoc.trimmedNonEmpty == nil {
            proposals[pIdx].parties[partyIdx].rawAliasInDoc = proposals[pIdx].parties[partyIdx].extractedName
        }
    }

    func selectMatchedPerson(_ personID: UUID?, partyItemID: UUID, in proposalID: UUID) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let partyIdx = proposals[pIdx].parties.firstIndex(where: { $0.id == partyItemID }) else {
            return
        }
        proposals[pIdx].parties[partyIdx].matchedPersonID = personID
        if let personID, let person = store?.data.persons.first(where: { $0.id == personID }) {
            let extracted = proposals[pIdx].parties[partyIdx].extractedName
            let sameAsPrimary = person.name.localizedCaseInsensitiveCompare(extracted) == .orderedSame
            let alreadyAlias = person.aliases.contains { $0.localizedCaseInsensitiveCompare(extracted) == .orderedSame }
            if !sameAsPrimary && !alreadyAlias {
                proposals[pIdx].parties[partyIdx].rawAliasInDoc = extracted
                proposals[pIdx].parties[partyIdx].rememberAsAlias = true
            }
        }
    }

    func selectNodeMutationStrategy(
        _ strategy: AINodeMutationStrategy,
        nodeItemID: UUID,
        in proposalID: UUID
    ) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let nIdx = proposals[pIdx].proposedNodes.firstIndex(where: { $0.id == nodeItemID }) else {
            return
        }
        proposals[pIdx].proposedNodes[nIdx].mutationStrategy = strategy
        refreshDuplicateWarning(at: pIdx)
    }

    func selectStatutoryAnchor(
        _ anchorID: UUID,
        nodeItemID: UUID,
        in proposalID: UUID
    ) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let nIdx = proposals[pIdx].proposedNodes.firstIndex(where: { $0.id == nodeItemID }),
              let candidate = proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates.first(where: { $0.id == anchorID }) else {
            return
        }

        proposals[pIdx].proposedNodes[nIdx].selectedDateAnchorID = anchorID
        recomputeNodeWithAnchorDate(candidate.date, proposalIndex: pIdx, nodeIndex: nIdx)
        refreshDuplicateWarning(at: pIdx)
        sortProposals()
    }

    func setManualStatutoryAnchorDate(
        _ date: Date,
        nodeItemID: UUID,
        in proposalID: UUID
    ) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let nIdx = proposals[pIdx].proposedNodes.firstIndex(where: { $0.id == nodeItemID }) else {
            return
        }

        let normalizedDay = calendar.startOfDay(for: date)
        let candidateID: UUID
        if let existingIdx = proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates.firstIndex(where: {
            $0.sourceDocumentName == "人工录入"
        }) {
            proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates[existingIdx].date = normalizedDay
            proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates[existingIdx].isRecommended = true
            candidateID = proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates[existingIdx].id
        } else {
            let manual = AIDateAnchorCandidate(
                label: "人工指定起算基准日",
                date: normalizedDay,
                sourceDocumentName: "人工录入",
                isRecommended: true
            )
            proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates.append(manual)
            candidateID = manual.id
        }

        proposals[pIdx].proposedNodes[nIdx].selectedDateAnchorID = candidateID
        recomputeNodeWithAnchorDate(normalizedDay, proposalIndex: pIdx, nodeIndex: nIdx)
        refreshDuplicateWarning(at: pIdx)
        sortProposals()
    }

    func selectFieldConflictOption(
        _ optionID: UUID,
        conflictID: UUID,
        in proposalID: UUID
    ) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let cIdx = proposals[pIdx].fieldConflicts.firstIndex(where: { $0.id == conflictID }),
              let option = proposals[pIdx].fieldConflicts[cIdx].options.first(where: { $0.id == optionID }) else {
            return
        }

        let prevSuppressedVouchers = conflictSuppressedVoucherIDs.removeValue(forKey: conflictID) ?? []
        let prevSuppressedNodes = conflictSuppressedNodeIDs.removeValue(forKey: conflictID) ?? []
        if !prevSuppressedVouchers.isEmpty || !prevSuppressedNodes.isEmpty {
            for otherIdx in proposals.indices where otherIdx != pIdx {
                for vIdx in proposals[otherIdx].proposedVouchers.indices
                    where prevSuppressedVouchers.contains(proposals[otherIdx].proposedVouchers[vIdx].id) {
                    proposals[otherIdx].proposedVouchers[vIdx].isSelected = true
                }
                for nIdx in proposals[otherIdx].proposedNodes.indices
                    where prevSuppressedNodes.contains(proposals[otherIdx].proposedNodes[nIdx].id) {
                    proposals[otherIdx].proposedNodes[nIdx].isSelected = true
                }
            }
        }

        proposals[pIdx].fieldConflicts[cIdx].selectedOptionID = optionID

        if let resolvedAmount = option.resolvedAmount, resolvedAmount > 0 {
            if let vIdx = proposals[pIdx].proposedVouchers.firstIndex(where: \.isSelected)
                ?? proposals[pIdx].proposedVouchers.indices.first {
                proposals[pIdx].proposedVouchers[vIdx].amount = resolvedAmount
            }

            var newlySuppressedVouchers: Set<UUID> = []
            var newlySuppressedNodes: Set<UUID> = []

            for otherIdx in proposals.indices where otherIdx != pIdx {
                guard proposalsShareCluster(proposals[pIdx], proposals[otherIdx]) else { continue }
                for vIdx in proposals[otherIdx].proposedVouchers.indices {
                    if proposals[otherIdx].proposedVouchers[vIdx].isSelected,
                       abs(proposals[otherIdx].proposedVouchers[vIdx].amount - resolvedAmount) < 1.0 {
                        proposals[otherIdx].proposedVouchers[vIdx].isSelected = false
                        newlySuppressedVouchers.insert(proposals[otherIdx].proposedVouchers[vIdx].id)
                    }
                }
                for nIdx in proposals[otherIdx].proposedNodes.indices {
                    let otherNode = proposals[otherIdx].proposedNodes[nIdx]
                    guard otherNode.isSelected else { continue }
                    if option.followUpTodoAmount == nil {
                        if looksLikeRemainderNode(otherNode) {
                            proposals[otherIdx].proposedNodes[nIdx].isSelected = false
                            newlySuppressedNodes.insert(otherNode.id)
                        }
                    } else if otherNode.status == .done,
                              let amt = otherNode.amount,
                              abs(amt - resolvedAmount) < 1.0 {
                        proposals[otherIdx].proposedNodes[nIdx].isSelected = false
                        newlySuppressedNodes.insert(otherNode.id)
                    }
                }
            }

            if !newlySuppressedVouchers.isEmpty {
                conflictSuppressedVoucherIDs[conflictID] = newlySuppressedVouchers
            }
            if !newlySuppressedNodes.isEmpty {
                conflictSuppressedNodeIDs[conflictID] = newlySuppressedNodes
            }
        }

        refreshDuplicateWarning(at: pIdx)
        sortProposals()
    }

    func rerunSourceItem(_ itemID: UUID, withRoleID roleID: UUID) async {
        guard let idx = sourceItems.firstIndex(where: { $0.id == itemID }) else { return }

        proposals.removeAll { $0.sourceItemIDs == [itemID] }
        sourceItems[idx].assignedRoleID = roleID
        sourceItems[idx].state = .queued

        let payload: IngestJobPayload
        if let prepared = sourceItems[idx].prepared {
            payload = .alreadyPrepared(prepared)
        } else if let url = sourceItems[idx].sourceURL {
            payload = .fileURL(url)
        } else if let png = sourceItems[idx].pastedImagePNGData {
            payload = .imageData(data: png, fileName: sourceItems[idx].displayName)
        } else if let text = sourceItems[idx].pastedRawText {
            payload = .plainText(text: text, fileName: sourceItems[idx].displayName, rawBytes: Data(text.utf8))
        } else {
            sourceItems[idx].state = .failed("缺少可重新识别的原始内容")
            return
        }

        let job = PendingIngestJob(
            itemID: itemID,
            payload: payload,
            lockedProjectID: sourceItems[idx].lockedProjectID ?? lockedProjectID,
            forcedRoleID: roleID
        )
        await runBoundedBatch([job])
    }

    func clearCompleted() {
        let removedIDs = Set(sourceItems.filter { $0.state.isFinished }.map(\.id))
        sourceItems.removeAll { $0.state.isFinished }
        proposals.removeAll { proposal in
            !proposal.sourceItemIDs.isEmpty && proposal.sourceItemIDs.allSatisfy { removedIDs.contains($0) }
        }
        let activeConflictIDs = Set(proposals.flatMap { $0.fieldConflicts.map(\.id) })
        conflictSuppressedVoucherIDs = conflictSuppressedVoucherIDs.filter { activeConflictIDs.contains($0.key) }
        conflictSuppressedNodeIDs = conflictSuppressedNodeIDs.filter { activeConflictIDs.contains($0.key) }
        if sourceItems.isEmpty {
            statusBanner = nil
        }
    }

    func resetAll() {
        sourceItems.removeAll()
        proposals.removeAll()
        conflictSuppressedVoucherIDs.removeAll()
        conflictSuppressedNodeIDs.removeAll()
        lockedProjectID = nil
        statusBanner = nil
        lastCommitReport = nil
    }

    @discardableResult
    func commitApprovedProposals() -> Result<AICommitReport, AICommitError> {
        guard let store else {
            return .failure(.writeProtected("应用状态存储已释放，无法提交"))
        }
        if store.isWriteProtectedForSafety {
            return .failure(.writeProtected(store.safetyBannerMessage ?? "工作区当前处于只读保护状态，无法入库"))
        }

        let selected = proposals.filter(\.isSelected)
        guard !selected.isEmpty else {
            return .failure(.noSelectedProposals)
        }

        let missingAnchorNodeTitles = selected.flatMap { proposal -> [String] in
            guard proposal.hasMissingStatutoryAnchor else { return [] }
            return proposal.proposedNodes
                .filter { $0.isSelected && $0.isMissingStatutoryAnchor }
                .map(\.title)
        }
        if !missingAnchorNodeTitles.isEmpty {
            return .failure(.missingStatutoryAnchors(nodeTitles: missingAnchorNodeTitles))
        }

        let unresolvedTitles = selected
            .filter(\.hasUnresolvedDisambiguation)
            .map(\.sourceDisplayTitle)
        if !unresolvedTitles.isEmpty {
            return .failure(.unresolvedDisambiguation(proposalTitles: unresolvedTitles))
        }

        let existingProjectIDs = Set(store.data.projects.map(\.id))
        var missingNewNames: [String] = []
        for proposal in selected where proposal.selectedIntent != .draftNoticeOnly {
            switch proposal.targetChoice {
            case .existingCase(let pid):
                if !existingProjectIDs.contains(pid) {
                    return .failure(.targetProjectNotFound(pid))
                }
            case .createNewCase:
                if proposal.proposedProject?.name.trimmedNonEmpty == nil {
                    missingNewNames.append(proposal.sourceDisplayTitle)
                }
            case .needsUserSelection:
                return .failure(.unresolvedDisambiguation(proposalTitles: [proposal.sourceDisplayTitle]))
            }
        }
        if !missingNewNames.isEmpty {
            return .failure(.missingNewCaseName(proposalTitles: missingNewNames))
        }

        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let referencedSourceIDs = Set(selected.flatMap(\.sourceItemIDs))
        var resolvedFileURLBySourceID: [UUID: URL] = [:]
        var newlyPersistedCaptureBySourceID: [UUID: URL] = [:]

        for sid in referencedSourceIDs {
            guard let item = sourceByID[sid] else { continue }
            if let existingURL = item.sourceURL {
                resolvedFileURLBySourceID[sid] = existingURL
            } else if let pngData = item.pastedImagePNGData {
                do {
                    let savedURL = try persistPastedCapture(
                        data: pngData,
                        displayName: item.displayName,
                        sha256: item.contentSHA256
                    )
                    resolvedFileURLBySourceID[sid] = savedURL
                    newlyPersistedCaptureBySourceID[sid] = savedURL
                } catch {
                    return .failure(.captureSaveFailed(error.localizedDescription))
                }
            }
        }

        let primaryRoleID = selected.first?.assignedRoleID
        let primaryRole = profileStore.roleProfiles.first(where: { $0.id == primaryRoleID })
            ?? profileStore.selectedRoleProfile
        let resolvedEndpoint = profileStore.resolvedEndpoint(for: primaryRole)
        let referencedItems = referencedSourceIDs.compactMap { sourceByID[$0] }
        let allOffline = !referencedItems.isEmpty && referencedItems.allSatisfy(\.usedOfflineFallback)
        let providerKind = allOffline
            ? "localOfflineRuleEngine"
            : (resolvedEndpoint?.protocolKind.rawValue ?? "openAICompatible")
        let modelIdentifier = allOffline
            ? "LocalHeuristicEngine"
            : (primaryRole.preferredModelOverride.trimmedNonEmpty
                ?? resolvedEndpoint?.selectedModel.trimmedNonEmpty
                ?? resolvedEndpoint?.discoveredModels.first?.trimmedNonEmpty
                ?? "unknown")
        let delegatedActor = primaryRole.makeDelegatedActorSnapshot(
            providerKind: providerKind,
            modelIdentifier: modelIdentifier,
            sourceCount: max(1, referencedSourceIDs.count)
        )

        let now = nowProvider()
        let nowStartOfDay = calendar.startOfDay(for: now)
        let fileNamesSummary = referencedItems.map(\.displayName).prefix(3).joined(separator: "、")
        let detailNote = fileNamesSummary.isEmpty ? nil : "来源文书：\(fileNamesSummary)"
        let summaryHint = "AI 识别入库（\(primaryRole.name) · \(selected.count) 项提案）"

        struct MutationAccumulator {
            var createdProjectIDs: [UUID] = []
            var updatedProjectIDs: [UUID] = []
            var createdNodeIDs: [UUID] = []
            var rescheduledNodeIDs: [UUID] = []
            var createdLinkIDs: [UUID] = []
            var createdVoucherIDs: [UUID] = []
            var createdPersonIDs: [UUID] = []
            var updatedPersonAliasIDs: [UUID] = []
            var noticeDrafts: [AINoticeDraft] = []
            var projectIDsBySourceID: [UUID: Set<UUID>] = [:]
        }

        let hasDataMutatingProposals = selected.contains { $0.selectedIntent != .draftNoticeOnly }

        let (acc, auditEntryID): (MutationAccumulator, UUID?)
        if hasDataMutatingProposals {
            (acc, auditEntryID) = store.performAIAuditedDataMutation(
                delegatedActor: delegatedActor,
                summaryHint: summaryHint,
                detailNote: detailNote
            ) { working in
                var state = MutationAccumulator()
                var newPersonIDByLowerName: [String: UUID] = [:]
                var newProjectIDByLowerName: [String: UUID] = [:]
                var proposedNodeIDToRealNodeID: [UUID: UUID] = [:]
                var committedPaymentNodeKeys: [(projectID: UUID, amount: Double, day: Date)] = []
                var resolvedTargetProjectIDByProposalID: [UUID: UUID] = [:]
                var sourceAttachmentsByProposalID: [UUID: [DocumentAttachment]] = [:]
                var touchedAnyNodeByProposalID: [UUID: Bool] = [:]

                let roleByID = Dictionary(
                    profileStore.roleProfiles.map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                func allowedEntityTypes(for proposal: AIExtractionProposal) -> Set<AuditEntityType> {
                    (roleByID[proposal.assignedRoleID] ?? primaryRole).allowedEntityTypes
                }

                var resolvedPartyRefsByProposalID: [UUID: [PartyReference]] = [:]
                for proposal in selected where proposal.selectedIntent != .draftNoticeOnly {
                    let allowsPersonMutation = allowedEntityTypes(for: proposal).contains(.person)
                    var refs: [PartyReference] = []
                    for party in proposal.parties {
                        var finalPersonID: UUID? = nil

                        if let matchedID = party.matchedPersonID,
                           let personIdx = working.persons.firstIndex(where: { $0.id == matchedID }) {
                            finalPersonID = matchedID
                            if allowsPersonMutation && party.rememberAsAlias,
                               let aliasText = (party.rawAliasInDoc.trimmedNonEmpty ?? party.extractedName.trimmedNonEmpty) {
                                let sameAsPrimary = working.persons[personIdx].name.localizedCaseInsensitiveCompare(aliasText) == .orderedSame
                                let alreadySaved = working.persons[personIdx].aliases.contains {
                                    $0.localizedCaseInsensitiveCompare(aliasText) == .orderedSame
                                }
                                if !sameAsPrimary && !alreadySaved {
                                    working.persons[personIdx].aliases.append(aliasText)
                                    if !state.updatedPersonAliasIDs.contains(matchedID) {
                                        state.updatedPersonAliasIDs.append(matchedID)
                                    }
                                }
                            }
                        } else if let cleanName = party.extractedName.trimmedNonEmpty {
                            let lowerKey = cleanName.lowercased()
                            if let existing = working.persons.first(where: { $0.name.lowercased() == lowerKey }) {
                                finalPersonID = existing.id
                            } else if let cachedNew = newPersonIDByLowerName[lowerKey] {
                                finalPersonID = cachedNew
                            } else if allowsPersonMutation {
                                let created = Person(
                                    name: cleanName,
                                    kind: Person.inferredKind(forName: cleanName)
                                )
                                working.persons.append(created)
                                newPersonIDByLowerName[lowerKey] = created.id
                                state.createdPersonIDs.append(created.id)
                                finalPersonID = created.id
                            }
                        }

                        if let pid = finalPersonID,
                           !refs.contains(where: { $0.personId == pid }) {
                            refs.append(PartyReference(personId: pid, role: party.role, side: party.side))
                        }
                    }
                    resolvedPartyRefsByProposalID[proposal.id] = refs
                }

                for proposal in selected {
                    if proposal.selectedIntent == .draftNoticeOnly {
                        if let draft = proposal.noticeDraft {
                            state.noticeDrafts.append(draft)
                        }
                        continue
                    }

                    let targetProjectID: UUID
                    switch proposal.targetChoice {
                    case .existingCase(let pid):
                        targetProjectID = pid
                        if let pIdx = working.projects.firstIndex(where: { $0.id == pid }) {
                            applyProjectEnrichment(
                                to: &working.projects[pIdx],
                                proposal: proposal,
                                partyRefs: resolvedPartyRefsByProposalID[proposal.id] ?? []
                            )
                            if !state.updatedProjectIDs.contains(pid) {
                                state.updatedProjectIDs.append(pid)
                            }
                        }

                    case .createNewCase:
                        let fields = proposal.proposedProject ?? AIProposedProjectFields(name: proposal.sourceDisplayTitle)
                        let cleanName = fields.name.trimmedNonEmpty ?? proposal.sourceDisplayTitle
                        let nameKey = cleanName.lowercased()
                        if let existingNewID = newProjectIDByLowerName[nameKey],
                           let pIdx = working.projects.firstIndex(where: { $0.id == existingNewID }) {
                            targetProjectID = existingNewID
                            applyProjectEnrichment(
                                to: &working.projects[pIdx],
                                proposal: proposal,
                                partyRefs: resolvedPartyRefsByProposalID[proposal.id] ?? []
                            )
                        } else {
                            let initialProceedings: [CaseProceeding]
                            if let proc = proposal.proposedProceeding {
                                initialProceedings = [proc]
                            } else if fields.caseNumber.trimmedNonEmpty != nil || fields.court.trimmedNonEmpty != nil {
                                let inferredStage = fields.caseNumber.map(ProceedingStage.infer(from:)) ?? .firstInstance
                                initialProceedings = [
                                    CaseProceeding(
                                        stage: inferredStage,
                                        caseNumber: fields.caseNumber.trimmedNonEmpty,
                                        court: fields.court.trimmedNonEmpty
                                    ),
                                ]
                            } else {
                                initialProceedings = []
                            }

                            let initialFinancials = CaseFinancials(
                                claimAmount: fields.claimAmount,
                                frozenAmount: fields.frozenAmount,
                                direction: fields.direction
                            ).sanitized()

                            let newProject = Project(
                                name: cleanName,
                                color: fields.color,
                                caseNumber: fields.caseNumber.trimmedNonEmpty,
                                parties: resolvedPartyRefsByProposalID[proposal.id] ?? [],
                                court: fields.court.trimmedNonEmpty,
                                caseStatus: .active,
                                businessProject: fields.businessProject.trimmedNonEmpty,
                                causeOfAction: fields.causeOfAction.trimmedNonEmpty,
                                caseSummary: fields.caseSummary.trimmedNonEmpty,
                                registrationUnit: fields.registrationUnit.trimmedNonEmpty,
                                riskHighlights: fields.riskHighlights,
                                extraNote: fields.extraNote.trimmedNonEmpty,
                                proceedings: initialProceedings,
                                currentProceedingID: initialProceedings.last?.id,
                                financials: initialFinancials
                            )
                            working.projects.append(newProject)
                            newProjectIDByLowerName[nameKey] = newProject.id
                            state.createdProjectIDs.append(newProject.id)
                            targetProjectID = newProject.id
                        }

                    case .needsUserSelection:
                        continue
                    }

                    for sid in proposal.sourceItemIDs {
                        state.projectIDsBySourceID[sid, default: []].insert(targetProjectID)
                    }
                    resolvedTargetProjectIDByProposalID[proposal.id] = targetProjectID

                    let docCategory = documentCategory(for: proposal.documentKind)
                    let sourceAttachments: [DocumentAttachment] = proposal.sourceItemIDs.compactMap { sid in
                        guard let url = resolvedFileURLBySourceID[sid] else { return nil }
                        return DocumentStoreService.makeAttachment(
                            from: url,
                            category: docCategory,
                            note: "AI 识别原件（\(primaryRole.name)）"
                        )
                    }
                    sourceAttachmentsByProposalID[proposal.id] = sourceAttachments

                    var touchedAnyNodeForProposal = false

                    let shouldRecordVouchers = proposal.selectedIntent == .recordFulfilledVoucher
                        || (proposal.selectedIntent == .createOrUpdateCaseAndNodes && !proposal.proposedVouchers.isEmpty)
                    if shouldRecordVouchers,
                       let pIdx = working.projects.firstIndex(where: { $0.id == targetProjectID }) {
                        let resolvedConflictAmount = proposal.fieldConflicts
                            .compactMap { $0.selectedOption?.resolvedAmount }
                            .first(where: { $0.isFinite && $0 > 0 })
                        var appliedConflictOverride = false

                        for proposedVoucher in proposal.proposedVouchers where proposedVoucher.isSelected {
                            var adjusted = proposedVoucher
                            if !appliedConflictOverride, let overrideAmount = resolvedConflictAmount {
                                adjusted.amount = overrideAmount
                                appliedConflictOverride = true
                            }
                            let voucher = adjusted.toFinancialVoucher(
                                attachmentID: sourceAttachments.first?.id,
                                createdAt: now
                            )
                            guard voucher.amount > 0 else { continue }
                            if let existingVIdx = working.projects[pIdx].vouchers.firstIndex(where: { $0.id == voucher.id }) {
                                working.projects[pIdx].vouchers[existingVIdx] = voucher
                            } else {
                                working.projects[pIdx].vouchers.append(voucher)
                            }
                            state.createdVoucherIDs.append(voucher.id)

                            if voucher.countsTowardFulfilled {
                                var fin = working.projects[pIdx].financials ?? CaseFinancials(direction: voucher.direction)
                                fin.fulfilledAmount = (fin.fulfilledAmount ?? 0) + voucher.amount
                                if fin.direction == nil {
                                    fin.direction = voucher.direction
                                }
                                working.projects[pIdx].financials = fin.sanitized()
                            }
                        }
                    }

                    let proposalAllowedTypes = allowedEntityTypes(for: proposal)
                    let shouldMutateNodes: Bool = {
                        guard proposalAllowedTypes.contains(.node) else { return false }
                        switch proposal.selectedIntent {
                        case .createOrUpdateCaseAndNodes, .createPaymentTodoNode, .rescheduleExistingNode, .appendProceedingStage:
                            return true
                        case .recordFulfilledVoucher, .attachArchiveOnly, .draftNoticeOnly:
                            return false
                        }
                    }()

                    let currentProceedingID = working.projects.first(where: { $0.id == targetProjectID })?.currentProceedingID

                    if shouldMutateNodes {
                        for proposedNode in proposal.proposedNodes where proposedNode.isSelected {
                            let dates = proposedNode.resolvedDates(calendar: calendar)
                                ?? (start: nowStartOfDay, end: nowStartOfDay)
                            let finalReminders: [ReminderRule]
                            if proposedNode.deadlineKind == .statutory && proposedNode.reminders.isEmpty {
                                finalReminders = StatutoryDeadlineCalculator.safetyReminderRules(for: proposedNode.title)
                            } else {
                                finalReminders = proposedNode.reminders
                            }

                            switch proposedNode.mutationStrategy {
                            case .rescheduleExisting(let existingNodeID, _, _):
                                if let nIdx = working.nodes.firstIndex(where: { $0.id == existingNodeID }) {
                                    working.nodes[nIdx].end = dates.end
                                    if working.nodes[nIdx].start > dates.end || working.nodes[nIdx].isMilestone {
                                        working.nodes[nIdx].start = min(dates.start, dates.end)
                                    }
                                    if proposedNode.includesTime {
                                        working.nodes[nIdx].includesTime = true
                                    }
                                    if proposedNode.deadlineKind == .statutory {
                                        working.nodes[nIdx].deadlineKind = .statutory
                                        if working.nodes[nIdx].reminders.isEmpty {
                                            working.nodes[nIdx].reminders = finalReminders
                                        }
                                    }
                                    appendUniqueAttachments(sourceAttachments, into: &working.nodes[nIdx].attachments)
                                    if let noteText = proposedNode.notes.trimmedNonEmpty {
                                        working.nodes[nIdx].notes = appendUniqueNote(working.nodes[nIdx].notes, noteText)
                                    }
                                    proposedNodeIDToRealNodeID[proposedNode.id] = existingNodeID
                                    state.rescheduledNodeIDs.append(existingNodeID)
                                    touchedAnyNodeForProposal = true
                                    continue
                                }
                                let created = makeNode(
                                    from: proposedNode,
                                    projectID: targetProjectID,
                                    proceedingID: currentProceedingID,
                                    dates: dates,
                                    reminders: finalReminders,
                                    attachments: sourceAttachments
                                )
                                working.nodes.append(created)
                                proposedNodeIDToRealNodeID[proposedNode.id] = created.id
                                state.createdNodeIDs.append(created.id)
                                if let amt = created.amount {
                                    committedPaymentNodeKeys.append((targetProjectID, amt, calendar.startOfDay(for: created.end)))
                                }
                                touchedAnyNodeForProposal = true

                            case .createNew:
                                let created = makeNode(
                                    from: proposedNode,
                                    projectID: targetProjectID,
                                    proceedingID: currentProceedingID,
                                    dates: dates,
                                    reminders: finalReminders,
                                    attachments: sourceAttachments
                                )
                                working.nodes.append(created)
                                proposedNodeIDToRealNodeID[proposedNode.id] = created.id
                                state.createdNodeIDs.append(created.id)
                                if let amt = created.amount {
                                    committedPaymentNodeKeys.append((targetProjectID, amt, calendar.startOfDay(for: created.end)))
                                }
                                touchedAnyNodeForProposal = true

                            case .createFollowUpLinked(let predecessorNodeID, _, let linkKind):
                                let created = makeNode(
                                    from: proposedNode,
                                    projectID: targetProjectID,
                                    proceedingID: currentProceedingID,
                                    dates: dates,
                                    reminders: finalReminders,
                                    attachments: sourceAttachments
                                )
                                working.nodes.append(created)
                                proposedNodeIDToRealNodeID[proposedNode.id] = created.id
                                state.createdNodeIDs.append(created.id)
                                if let amt = created.amount {
                                    committedPaymentNodeKeys.append((targetProjectID, amt, calendar.startOfDay(for: created.end)))
                                }
                                touchedAnyNodeForProposal = true

                                if proposalAllowedTypes.contains(.nodeLink),
                                   working.nodes.contains(where: { $0.id == predecessorNodeID }) && predecessorNodeID != created.id {
                                    let link = NodeLink(
                                        sourceNodeID: predecessorNodeID,
                                        targetNodeID: created.id,
                                        kind: linkKind,
                                        note: "AI 识别后续程序关联"
                                    )
                                    working.links.append(link)
                                    state.createdLinkIDs.append(link.id)
                                }
                            }
                        }
                    }

                    touchedAnyNodeByProposalID[proposal.id] = touchedAnyNodeForProposal
                }

                for proposal in selected where proposal.selectedIntent != .draftNoticeOnly {
                    guard allowedEntityTypes(for: proposal).contains(.node),
                          let targetProjectID = resolvedTargetProjectIDByProposalID[proposal.id] else { continue }
                    let currentProceedingID = working.projects.first(where: { $0.id == targetProjectID })?.currentProceedingID
                    let sourceAttachments = sourceAttachmentsByProposalID[proposal.id] ?? []
                    var touchedAnyNodeForProposal = touchedAnyNodeByProposalID[proposal.id] ?? false

                    for conflict in proposal.fieldConflicts {
                        guard let opt = conflict.selectedOption,
                              let todoAmount = opt.followUpTodoAmount,
                              todoAmount > 0 else {
                            continue
                        }
                        let dueDate = opt.resolvedDate
                            ?? calendar.date(byAdding: .day, value: 7, to: nowStartOfDay)
                            ?? nowStartOfDay
                        let dueDay = calendar.startOfDay(for: dueDate)

                        let alreadyCommitted = committedPaymentNodeKeys.contains { entry in
                            entry.projectID == targetProjectID
                                && abs(entry.amount - todoAmount) < 1.0
                                && calendar.isDate(entry.day, inSameDayAs: dueDay)
                        }
                        if !alreadyCommitted {
                            let counterparty = proposal.proposedVouchers.first?.counterpartyName
                                ?? proposal.parties.first?.extractedName
                                ?? proposal.sourceDisplayTitle
                            let direction = proposal.proposedVouchers.first?.direction ?? .receivable
                            let todoNode = Node(
                                title: "尾款待办（\(counterparty)）",
                                projectID: targetProjectID,
                                kind: .task,
                                status: .notStarted,
                                start: dueDay,
                                end: dueDay,
                                includesTime: false,
                                deadlineKind: .planned,
                                scopeSummary: "跨文档金额核销差额尾款跟进",
                                attachments: sourceAttachments,
                                notes: opt.sourceDescription.trimmedNonEmpty,
                                proceedingID: currentProceedingID,
                                amount: todoAmount,
                                paymentDirection: direction
                            )
                            working.nodes.append(todoNode)
                            state.createdNodeIDs.append(todoNode.id)
                            committedPaymentNodeKeys.append((targetProjectID, todoAmount, dueDay))
                            touchedAnyNodeForProposal = true
                        }
                    }

                    if !touchedAnyNodeForProposal && !sourceAttachments.isEmpty
                        && (proposal.selectedIntent == .attachArchiveOnly || proposal.selectedIntent == .recordFulfilledVoucher) {
                        let firstVoucher = proposal.proposedVouchers.first(where: \.isSelected)
                        let archiveDate = firstVoucher?.issueDate.map { calendar.startOfDay(for: $0) } ?? nowStartOfDay
                        let archiveTitle = proposal.selectedIntent == .attachArchiveOnly
                            ? "归档文书：\(proposal.sourceDisplayTitle)"
                            : "财务凭证登记：\(proposal.sourceDisplayTitle)"
                        let archiveNode = Node(
                            title: archiveTitle,
                            projectID: targetProjectID,
                            kind: .milestone,
                            status: .done,
                            start: archiveDate,
                            end: archiveDate,
                            includesTime: false,
                            deadlineKind: .planned,
                            attachments: sourceAttachments,
                            notes: "AI 识别原件/截图持久化归档",
                            proceedingID: currentProceedingID,
                            amount: firstVoucher?.amount,
                            paymentDirection: firstVoucher?.direction
                        )
                        working.nodes.append(archiveNode)
                        state.createdNodeIDs.append(archiveNode.id)
                        touchedAnyNodeForProposal = true
                    }
                    touchedAnyNodeByProposalID[proposal.id] = touchedAnyNodeForProposal
                }

                for proposal in selected where proposal.selectedIntent != .draftNoticeOnly {
                    guard allowedEntityTypes(for: proposal).contains(.nodeLink) else { continue }
                    for proposedLink in proposal.proposedLinks where proposedLink.isSelected {
                        guard let srcID = proposedLink.sourceExistingNodeID ?? proposedLink.sourceProposedNodeID.flatMap({ proposedNodeIDToRealNodeID[$0] }),
                              let dstID = proposedLink.targetExistingNodeID ?? proposedLink.targetProposedNodeID.flatMap({ proposedNodeIDToRealNodeID[$0] }),
                              srcID != dstID,
                              working.nodes.contains(where: { $0.id == srcID }),
                              working.nodes.contains(where: { $0.id == dstID }) else {
                            continue
                        }
                        let duplicate = working.links.contains {
                            $0.sourceNodeID == srcID && $0.targetNodeID == dstID && $0.kind == proposedLink.kind
                        }
                        if !duplicate {
                            let link = NodeLink(
                                sourceNodeID: srcID,
                                targetNodeID: dstID,
                                kind: proposedLink.kind,
                                note: proposedLink.note,
                                notifyOnSourceDone: proposedLink.notifyOnSourceDone
                            )
                            working.links.append(link)
                            state.createdLinkIDs.append(link.id)
                        }
                    }
                }

                return state
            }
        } else {
            var draftAcc = MutationAccumulator()
            draftAcc.noticeDrafts = selected.compactMap(\.noticeDraft)
            (acc, auditEntryID) = (draftAcc, nil)
        }

        var recordedHashes: [String] = []
        if let auditEntryID {
            for sid in referencedSourceIDs {
                guard let item = sourceByID[sid], !item.contentSHA256.isEmpty else { continue }
                let relatedPIDs = Array(acc.projectIDsBySourceID[sid] ?? [])
                let record = IngestedDocumentRecord(
                    sourceSHA256: item.contentSHA256,
                    originalFileName: item.displayName,
                    ingestedAt: now,
                    auditEntryID: auditEntryID,
                    aiRoleName: primaryRole.name,
                    relatedProjectIDs: relatedPIDs
                )
                store.recordIngestedDocument(record)
                recordedHashes.append(record.sourceSHA256)
            }
        }

        for (sid, savedURL) in newlyPersistedCaptureBySourceID {
            if let idx = sourceItems.firstIndex(where: { $0.id == sid }) {
                sourceItems[idx].sourceURL = savedURL
            }
        }

        let committedIDs = Set(selected.map(\.id))
        proposals.removeAll { committedIDs.contains($0.id) }

        let summary = buildCommitSummaryMessage(
            createdProjects: acc.createdProjectIDs.count,
            createdNodes: acc.createdNodeIDs.count,
            rescheduledNodes: acc.rescheduledNodeIDs.count,
            createdVouchers: acc.createdVoucherIDs.count,
            learnedAliases: acc.updatedPersonAliasIDs.count,
            drafts: acc.noticeDrafts.count
        )
        let report = AICommitReport(
            auditEntryID: auditEntryID,
            createdProjectIDs: acc.createdProjectIDs,
            updatedProjectIDs: acc.updatedProjectIDs,
            createdNodeIDs: acc.createdNodeIDs,
            rescheduledNodeIDs: acc.rescheduledNodeIDs,
            createdLinkIDs: acc.createdLinkIDs,
            createdVoucherIDs: acc.createdVoucherIDs,
            createdPersonIDs: acc.createdPersonIDs,
            updatedPersonAliasIDs: acc.updatedPersonAliasIDs,
            recordedDocumentHashes: recordedHashes,
            noticeDrafts: acc.noticeDrafts,
            summaryMessage: summary
        )
        lastCommitReport = report
        store.showAIIngestFeedback(message: summary, canUndo: auditEntryID != nil)
        return .success(report)
    }

    private func findDuplicateRecord(forSHA256 sha256: String) -> IngestedDocumentRecord? {
        let normalized = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        if let persisted = store?.data.ingestedDocuments.first(where: { $0.sourceSHA256 == normalized }) {
            return persisted
        }
        if let activeInBatch = sourceItems.first(where: { item in
            guard item.contentSHA256 == normalized else { return false }
            if case .failed = item.state { return false }
            return true
        }) {
            return IngestedDocumentRecord(
                sourceSHA256: normalized,
                originalFileName: activeInBatch.displayName,
                ingestedAt: nowProvider(),
                auditEntryID: UUID(),
                aiRoleName: "当前识别队列"
            )
        }
        return nil
    }

    private func recomputeNodeWithAnchorDate(_ anchorDate: Date, proposalIndex pIdx: Int, nodeIndex nIdx: Int) {
        if proposals[pIdx].proposedNodes[nIdx].statutorySpec != nil {
            proposals[pIdx].proposedNodes[nIdx].statutorySpec?.anchorDate = anchorDate
            if let spec = proposals[pIdx].proposedNodes[nIdx].statutorySpec {
                let computed = StatutoryDeadlineCalculator.compute(spec: spec, calendar: calendar)
                if let deadline = computed.deadline {
                    proposals[pIdx].proposedNodes[nIdx].end = deadline
                    let existingStart = proposals[pIdx].proposedNodes[nIdx].start
                    proposals[pIdx].proposedNodes[nIdx].start = existingStart.map { min($0, deadline) } ?? deadline
                    if proposals[pIdx].proposedNodes[nIdx].reminders.isEmpty {
                        proposals[pIdx].proposedNodes[nIdx].reminders = StatutoryDeadlineCalculator.safetyReminderRules(
                            for: proposals[pIdx].proposedNodes[nIdx].title
                        )
                    }
                    proposals[pIdx].proposedNodes[nIdx].notes = appendUniqueNote(
                        proposals[pIdx].proposedNodes[nIdx].notes,
                        computed.explanation
                    )
                }
            }
        } else {
            let day = calendar.startOfDay(for: anchorDate)
            proposals[pIdx].proposedNodes[nIdx].end = day
            proposals[pIdx].proposedNodes[nIdx].start = proposals[pIdx].proposedNodes[nIdx].start.map { min($0, day) } ?? day
        }
    }

    private func refreshDuplicateWarning(at idx: Int) {
        guard proposals.indices.contains(idx), let store else { return }
        if case .existingCase(let pid) = proposals[idx].targetChoice {
            proposals[idx].duplicateAuditWarning = AIEntityResolutionEngine.detectSemanticDuplicateWarning(
                for: proposals[idx],
                targetProjectID: pid,
                appData: store.data,
                auditEntries: store.auditStore.entries,
                calendar: calendar
            )
        } else {
            proposals[idx].duplicateAuditWarning = nil
        }
    }

    private func combinedSourceText(for proposal: AIExtractionProposal) -> String {
        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return proposal.sourceItemIDs
            .compactMap { sourceByID[$0]?.prepared?.combinedText }
            .joined(separator: "\n")
    }

    private func sortProposals() {
        proposals.sort { lhs, rhs in
            if lhs.priorityRank != rhs.priorityRank {
                return lhs.priorityRank < rhs.priorityRank
            }
            if lhs.sourceDisplayTitle != rhs.sourceDisplayTitle {
                return lhs.sourceDisplayTitle.localizedCompare(rhs.sourceDisplayTitle) == .orderedAscending
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func applyProjectEnrichment(
        to project: inout Project,
        proposal: AIExtractionProposal,
        partyRefs: [PartyReference]
    ) {
        for ref in partyRefs {
            if !project.parties.contains(where: { $0.personId == ref.personId }) {
                project.parties.append(ref)
            }
        }

        if let fields = proposal.proposedProject,
           proposal.selectedIntent == .createOrUpdateCaseAndNodes || proposal.selectedIntent == .appendProceedingStage {
            if project.caseNumber.trimmedNonEmpty == nil, let cn = fields.caseNumber.trimmedNonEmpty {
                project.caseNumber = cn
            }
            if project.court.trimmedNonEmpty == nil, let court = fields.court.trimmedNonEmpty {
                project.court = court
            }
            if project.causeOfAction.trimmedNonEmpty == nil, let cause = fields.causeOfAction.trimmedNonEmpty {
                project.causeOfAction = cause
            }
            if project.caseSummary.trimmedNonEmpty == nil, let summary = fields.caseSummary.trimmedNonEmpty {
                project.caseSummary = summary
            }
            if project.businessProject.trimmedNonEmpty == nil, let bp = fields.businessProject.trimmedNonEmpty {
                project.businessProject = bp
            }
            if project.registrationUnit.trimmedNonEmpty == nil, let unit = fields.registrationUnit.trimmedNonEmpty {
                project.registrationUnit = unit
            }
            for risk in fields.riskHighlights where !project.riskHighlights.contains(risk) {
                project.riskHighlights.append(risk)
            }
            if let claim = fields.claimAmount, claim > 0, project.financials?.claimAmount == nil {
                var fin = project.financials ?? CaseFinancials()
                fin.claimAmount = claim
                if fin.direction == nil { fin.direction = fields.direction }
                project.financials = fin.sanitized()
            }
        }

        if let proc = proposal.proposedProceeding,
           proposal.selectedIntent == .appendProceedingStage || proposal.selectedIntent == .createOrUpdateCaseAndNodes {
            let normNewCN = proc.caseNumber.map(AIEntityResolutionEngine.normalizeCaseNumber) ?? ""
            let alreadyExists = project.proceedings.contains { existing in
                let normOld = existing.caseNumber.map(AIEntityResolutionEngine.normalizeCaseNumber) ?? ""
                if !normNewCN.isEmpty && !normOld.isEmpty {
                    return normOld == normNewCN
                }
                return existing.stage == proc.stage && normNewCN.isEmpty
            }
            if !alreadyExists && (proposal.selectedIntent == .appendProceedingStage || !normNewCN.isEmpty) {
                project.proceedings.append(proc)
                project.currentProceedingID = proc.id
            }
        }
    }

    private func makeNode(
        from proposed: AIProposedNodeItem,
        projectID: UUID,
        proceedingID: UUID?,
        dates: (start: Date, end: Date),
        reminders: [ReminderRule],
        attachments: [DocumentAttachment]
    ) -> Node {
        Node(
            id: proposed.id,
            title: proposed.title,
            projectID: projectID,
            kind: proposed.kind,
            status: proposed.status,
            start: dates.start,
            end: dates.end,
            includesTime: proposed.includesTime,
            deadlineKind: proposed.deadlineKind,
            scopeSummary: proposed.scopeSummary.trimmedNonEmpty,
            checklist: proposed.checklistTitles.map { ChecklistItem(title: $0) },
            reminders: reminders,
            attachments: attachments,
            notes: proposed.notes.trimmedNonEmpty,
            proceedingID: proceedingID,
            amount: proposed.amount,
            paymentDirection: proposed.paymentDirection
        )
    }

    private func appendUniqueAttachments(
        _ incoming: [DocumentAttachment],
        into existing: inout [DocumentAttachment]
    ) {
        for att in incoming {
            if !existing.contains(where: { $0.lastKnownPath == att.lastKnownPath }) {
                existing.append(att)
            }
        }
    }

    private func persistPastedCapture(
        data: Data,
        displayName: String,
        sha256: String
    ) throws -> URL {
        try FileManager.default.createDirectory(
            at: capturesDirectoryURL,
            withIntermediateDirectories: true
        )
        let invalidChars = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.newlines).union(.controlCharacters)
        let baseName = displayName
            .components(separatedBy: invalidChars)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = baseName.isEmpty ? "capture.png" : baseName
        let fileNameWithExt = cleaned.lowercased().hasSuffix(".png") ? cleaned : "\(cleaned).png"
        let prefix = sha256.isEmpty ? UUID().uuidString.prefix(8) : sha256.prefix(16)
        let targetURL = capturesDirectoryURL.appendingPathComponent("\(prefix)-\(fileNameWithExt)")
        if !FileManager.default.fileExists(atPath: targetURL.path) {
            try data.write(to: targetURL, options: [.atomic])
        }
        return targetURL
    }

    private func documentCategory(for kind: AIDocumentKind) -> DocumentCategory {
        switch kind {
        case .courtSummons, .courtRulingOrJudgment, .deliveryReceipt:
            return .courtOrder
        case .pleadingOrEvidence:
            return .pleading
        case .invoiceOrReceipt, .erpScreenshot:
            return .evidence
        case .chatScreenshot, .generalNotice:
            return .correspondence
        case .excelLedger:
            return .other
        }
    }

    private func buildCommitSummaryMessage(
        createdProjects: Int,
        createdNodes: Int,
        rescheduledNodes: Int,
        createdVouchers: Int,
        learnedAliases: Int,
        drafts: Int
    ) -> String {
        var parts: [String] = []
        if createdProjects > 0 { parts.append("新建 \(createdProjects) 个案件") }
        if createdNodes > 0 { parts.append("新增 \(createdNodes) 个节点") }
        if rescheduledNodes > 0 { parts.append("调整 \(rescheduledNodes) 个既有节点排期") }
        if createdVouchers > 0 { parts.append("登记 \(createdVouchers) 张财务票据") }
        if learnedAliases > 0 { parts.append("记住 \(learnedAliases) 个简称别名") }
        if drafts > 0 { parts.append("生成 \(drafts) 份草稿") }
        if parts.isEmpty {
            return "AI 识别结果已同步"
        }
        return "AI 入库完成：\(parts.joined(separator: "、"))"
    }

    func makeGrounding(
        sourceID: UUID,
        prepared: PreparedIngestDocument? = nil,
        pageRef: String?,
        quote: String?,
        boundingBox: CGRectCodable? = nil,
        confidence: String?
    ) -> AIGroundedSpan? {
        let trimmedPageRef = pageRef.trimmedNonEmpty
        let trimmedQuote = quote.trimmedNonEmpty
        guard trimmedPageRef != nil || trimmedQuote != nil || boundingBox != nil else { return nil }

        var resolvedBox = boundingBox
        var resolvedPageRef = trimmedPageRef

        if resolvedBox == nil,
           let trimmedQuote,
           let doc = prepared ?? sourceItems.first(where: { $0.id == sourceID })?.prepared {
            let preferredPageNumber: Int? = trimmedPageRef.flatMap { ref in
                let digits = ref.filter(\.isNumber)
                guard let num = Int(digits), num > 0 else { return nil }
                return num
            }

            let candidatePages: [PreparedDocumentPage]
            if let preferredPageNumber,
               let matchedPage = doc.pages.first(where: { $0.pageNumber == preferredPageNumber }) {
                candidatePages = [matchedPage] + doc.pages.filter { $0.pageNumber != preferredPageNumber }
            } else {
                candidatePages = doc.pages
            }

            for page in candidatePages where !page.ocrRegions.isEmpty {
                if let exactRegion = page.ocrRegions.first(where: {
                    $0.text.localizedCaseInsensitiveContains(trimmedQuote)
                }) {
                    resolvedBox = exactRegion.topLeftBoundingBox
                    if resolvedPageRef == nil {
                        resolvedPageRef = "第 \(page.pageNumber) 页"
                    }
                    break
                }
                if let bestContained = page.ocrRegions
                    .filter({ $0.text.count >= 2 && trimmedQuote.localizedCaseInsensitiveContains($0.text) })
                    .max(by: { $0.text.count < $1.text.count }) {
                    resolvedBox = bestContained.topLeftBoundingBox
                    if resolvedPageRef == nil {
                        resolvedPageRef = "第 \(page.pageNumber) 页"
                    }
                    break
                }
            }
        }

        return AIGroundedSpan(
            sourceFileID: sourceID,
            pageOrRegionRef: resolvedPageRef,
            quote: trimmedQuote,
            boundingBox: resolvedBox,
            confidence: parseConfidence(confidence)
        )
    }

    private func appendUniqueNote(_ existing: String?, _ addition: String) -> String {
        guard let cleanAdd = addition.trimmedNonEmpty else { return existing ?? "" }
        guard let current = existing.trimmedNonEmpty else { return cleanAdd }
        if current.contains(cleanAdd) { return current }
        return "\(current)\n\(cleanAdd)"
    }

    private func parseConfidence(_ raw: String?) -> AIConfidenceLevel {
        guard let lower = raw.trimmedNonEmpty?.lowercased() else { return .medium }
        return AIConfidenceLevel(rawValue: lower) ?? .medium
    }

    private func parsePartyRole(_ raw: String) -> PartyRole? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = PartyRole(rawValue: trimmed) { return exact }
        for role in PartyRole.allCases where role.label == trimmed {
            return role
        }
        return nil
    }

    private func parsePartySide(_ raw: String) -> PartySide? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = PartySide(rawValue: trimmed) { return exact }
        for side in PartySide.allCases where side.label == trimmed {
            return side
        }
        return nil
    }

    private func parsePaymentDirection(_ raw: String) -> PaymentDirection? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = PaymentDirection(rawValue: trimmed) { return exact }
        if trimmed.contains("应收") || trimmed.contains("收款") || trimmed.contains("回款") { return .receivable }
        if trimmed.contains("应付") || trimmed.contains("付款") || trimmed.contains("支付") { return .payable }
        return nil
    }

    private func parseProceedingStage(_ raw: String) -> ProceedingStage {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = ProceedingStage(rawValue: trimmed) { return exact }
        return ProceedingStage.infer(from: trimmed)
    }
}
