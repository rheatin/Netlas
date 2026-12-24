import Foundation
import CryptoKit
import Observation

/// 加密链式审计日志存储（支持 JSONL 追加、断尾修复、O(1) 索引查询、批注、脱敏与检查点裁剪）。
@MainActor
@Observable
final class AuditLogStore {
    private(set) var auditRevision: UInt64 = 0
    /// 物化后的审计条目，按时间倒序排列（index 0 为最新）。
    private(set) var entries: [AuditLogEntry] = []
    private(set) var hadTornTailRecovery: Bool = false
    private(set) var diskRecoveryIssue: String?
    private(set) var prunedEntryCountTotal: Int = 0

    @ObservationIgnored private var records: [ChainedAuditRecord] = []
    @ObservationIgnored private var entriesByID: [UUID: AuditLogEntry] = [:]
    @ObservationIgnored private var entriesByEntityID: [UUID: [AuditLogEntry]] = [:]
    @ObservationIgnored private var entriesByProjectID: [UUID: [AuditLogEntry]] = [:]

    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let backupsDirectoryURL: URL?
    @ObservationIgnored private let ioQueue: DispatchQueue
    @ObservationIgnored private let inMemoryOnly: Bool
    @ObservationIgnored private var cachedFileSizeBytes: Int64 = 0
    @ObservationIgnored private var hasUnpersistedRecords: Bool = false

    var logFileSizeBytes: Int64 { cachedFileSizeBytes }
    var logFileURL: URL? { fileURL }

    init(
        fileURL: URL?,
        backupsDirectoryURL: URL?,
        ioQueue: DispatchQueue,
        inMemoryOnly: Bool = false
    ) {
        self.fileURL = fileURL
        self.backupsDirectoryURL = backupsDirectoryURL
        self.ioQueue = ioQueue
        self.inMemoryOnly = inMemoryOnly
        if !inMemoryOnly, fileURL != nil {
            loadFromDisk()
        }
    }

    // MARK: - O(1) 查询与完整性校验

    func entry(with id: UUID) -> AuditLogEntry? {
        entriesByID[id]
    }

    func entries(forEntityID id: UUID, limit: Int? = nil) -> [AuditLogEntry] {
        let list = entriesByEntityID[id] ?? []
        if let limit, limit >= 0, list.count > limit {
            return Array(list.prefix(limit))
        }
        return list
    }

    func entries(forProjectID id: UUID, limit: Int? = nil) -> [AuditLogEntry] {
        let list = entriesByProjectID[id] ?? []
        if let limit, limit >= 0, list.count > limit {
            return Array(list.prefix(limit))
        }
        return list
    }

    func verifyIntegrity() -> AuditChainVerificationResult {
        AuditHashChain.verify(records: records)
    }

    func dismissDiskRecoveryIssue() {
        diskRecoveryIssue = nil
    }

    /// 扫描未脱敏审计历史中已不在当前工作区的已删除案件，供设置页按案卷脱敏清除历史记录。
    func redactableHistoricalProjects(excludingLiveProjectIDs liveIDs: Set<UUID>) -> [(id: UUID, name: String)] {
        var bestNameByID: [UUID: (priority: Int, name: String)] = [:]
        var orderedIDs: [UUID] = []
        var seenIDs: Set<UUID> = []

        for entry in entries where !entry.isRedacted {
            for pid in entry.relatedProjectIDs where !liveIDs.contains(pid) {
                if seenIDs.insert(pid).inserted {
                    orderedIDs.append(pid)
                }
                for change in entry.changes {
                    if change.entityType == .project && change.entityID == pid,
                       let title = change.entityTitleSnapshot.trimmedNonEmpty ?? change.projectNameSnapshot.trimmedNonEmpty {
                        let existing = bestNameByID[pid]
                        if existing == nil || 3 > existing!.priority {
                            bestNameByID[pid] = (3, title)
                        }
                    } else if change.relatedProjectIDs == [pid],
                              let name = change.projectNameSnapshot.trimmedNonEmpty {
                        let existing = bestNameByID[pid]
                        if existing == nil || 2 > existing!.priority {
                            bestNameByID[pid] = (2, name)
                        }
                    } else if change.relatedProjectIDs.contains(pid),
                              let name = change.projectNameSnapshot.trimmedNonEmpty {
                        let existing = bestNameByID[pid]
                        if existing == nil || 1 > existing!.priority {
                            bestNameByID[pid] = (1, name)
                        }
                    }
                }
            }
        }

        return orderedIDs.map { pid in
            (id: pid, name: bestNameByID[pid]?.name ?? "已删除案件（\(pid.uuidString.prefix(8))）")
        }
    }

    // MARK: - 写入、批注、脱敏与裁剪

    private var nextChainPreviousHash: String {
        guard let last = records.last else { return AuditHashChain.genesisPreviousHash }
        if last.kind == .checkpoint, let cp = last.checkpointPayload {
            return cp.prunedTipHash
        }
        return last.recordHash
    }

    @discardableResult
    func appendEntry(
        actor: AuditActorSnapshot,
        delegatedActor: AuditDelegatedActorSnapshot? = nil,
        source: AuditActionSource,
        revertedTargetEntryID: UUID? = nil,
        summary: String,
        detailNote: String? = nil,
        relatedProjectIDs: [UUID],
        changes: [AuditEntityChange],
        recordedAt: Date = Date(),
        persistToDisk: Bool = true
    ) -> AuditLogEntry {
        let sequence = (records.last?.sequence ?? 0) + 1
        let previousHash = nextChainPreviousHash
        let entryID = UUID()
        let epochMillis = Int64((recordedAt.timeIntervalSince1970 * 1000.0).rounded())

        let payload = AuditEntryPayload(
            redactionSaltHex: AuditEntryPayload.generateSaltHex(),
            summary: summary,
            detailNote: detailNote.trimmedNonEmpty,
            relatedProjectIDs: relatedProjectIDs,
            changes: changes
        )

        let record: ChainedAuditRecord
        if let built = try? AuditHashChain.makeEntryRecord(
            sequence: sequence,
            entryID: entryID,
            recordedAtEpochMillis: epochMillis,
            actor: actor,
            delegatedActor: delegatedActor,
            source: source,
            revertedTargetEntryID: revertedTargetEntryID,
            previousHash: previousHash,
            payload: payload
        ) {
            record = built
        } else {
            // 极端编码回退（理论上永不触发）
            record = ChainedAuditRecord(
                sequence: sequence,
                kind: .entry,
                entryID: entryID,
                recordedAtEpochMillis: epochMillis,
                actor: actor,
                delegatedActor: delegatedActor,
                source: source,
                revertedTargetEntryID: revertedTargetEntryID,
                isRedacted: false,
                payloadCommitment: String(repeating: "0", count: 64),
                previousHash: previousHash,
                recordHash: String(repeating: "0", count: 64),
                entryPayload: payload
            )
        }

        records.append(record)

        let materialized = AuditLogEntry(
            id: entryID,
            sequence: sequence,
            recordedAtEpochMillis: epochMillis,
            actor: actor,
            delegatedActor: delegatedActor,
            source: source,
            revertedTargetEntryID: revertedTargetEntryID,
            relatedProjectIDs: payload.relatedProjectIDs,
            isRedacted: false,
            summary: payload.summary,
            detailNote: payload.detailNote,
            changes: payload.changes,
            annotations: [],
            isRevertedLater: false,
            recordHash: record.recordHash,
            previousHash: record.previousHash
        )

        if revertedTargetEntryID != nil {
            rebuildMaterializedEntries()
        } else {
            entries.insert(materialized, at: 0)
            entriesByID[materialized.id] = materialized
            var seenEntityIDs: Set<UUID> = []
            for change in materialized.changes where seenEntityIDs.insert(change.entityID).inserted {
                entriesByEntityID[change.entityID, default: []].insert(materialized, at: 0)
            }
            var seenProjectIDs: Set<UUID> = []
            for pid in materialized.relatedProjectIDs where seenProjectIDs.insert(pid).inserted {
                entriesByProjectID[pid, default: []].insert(materialized, at: 0)
            }
        }

        auditRevision &+= 1
        if !inMemoryOnly {
            if persistToDisk {
                if hasUnpersistedRecords {
                    hasUnpersistedRecords = false
                    enqueueAtomicRewriteAllRecords()
                } else {
                    enqueueAppendRecord(record)
                }
            } else {
                hasUnpersistedRecords = true
            }
        }
        return materialized
    }

    @discardableResult
    func appendAnnotation(
        entryID: UUID,
        note: String,
        actor: AuditActorSnapshot,
        now: Date = Date(),
        persistToDisk: Bool = true
    ) -> AuditAnnotationRecord? {
        guard let trimmedNote = note.trimmedNonEmpty else { return nil }
        guard let targetRecord = records.first(where: {
            $0.kind == .entry && $0.entryID == entryID && !$0.isRedacted
        }) else {
            return nil
        }

        let sequence = (records.last?.sequence ?? 0) + 1
        let previousHash = nextChainPreviousHash
        let epochMillis = Int64((now.timeIntervalSince1970 * 1000.0).rounded())

        let annotation = AuditAnnotationRecord(
            targetEntryID: entryID,
            targetSequence: targetRecord.sequence,
            note: trimmedNote,
            author: actor,
            annotatedAtEpochMillis: epochMillis
        )

        guard let record = try? AuditHashChain.makeAnnotationRecord(
            sequence: sequence,
            recordedAtEpochMillis: epochMillis,
            actor: actor,
            previousHash: previousHash,
            payload: annotation
        ) else {
            return nil
        }

        records.append(record)
        rebuildMaterializedEntries()
        auditRevision &+= 1

        if !inMemoryOnly {
            if persistToDisk {
                if hasUnpersistedRecords {
                    hasUnpersistedRecords = false
                    enqueueAtomicRewriteAllRecords()
                } else {
                    enqueueAppendRecord(record)
                }
            } else {
                hasUnpersistedRecords = true
            }
        }
        return annotation
    }

    @discardableResult
    func redactProjectHistory(
        projectID: UUID,
        reasonLabel: String = "涉密案卷历史脱敏清除",
        actor: AuditActorSnapshot,
        now: Date = Date(),
        persistToDisk: Bool = true
    ) -> Int {
        var matchingEntryIndices: [Int] = []
        var redactedEntryIDs: Set<UUID> = []
        var targetSequenceSet: Set<UInt64> = []

        for idx in records.indices where records[idx].kind == .entry && !records[idx].isRedacted {
            guard let payload = records[idx].entryPayload else { continue }
            let matches = payload.relatedProjectIDs.contains(projectID)
                || payload.changes.contains {
                    $0.relatedProjectIDs.contains(projectID)
                        || ($0.entityType == .project && $0.entityID == projectID)
                }
            if matches {
                matchingEntryIndices.append(idx)
                targetSequenceSet.insert(records[idx].sequence)
                if let eid = records[idx].entryID {
                    redactedEntryIDs.insert(eid)
                }
            }
        }

        guard !matchingEntryIndices.isEmpty else { return 0 }

        var matchingAnnotationIndices: [Int] = []
        for idx in records.indices where records[idx].kind == .annotation && !records[idx].isRedacted {
            if let ann = records[idx].annotationPayload,
               redactedEntryIDs.contains(ann.targetEntryID) {
                matchingAnnotationIndices.append(idx)
                targetSequenceSet.insert(records[idx].sequence)
            }
        }

        let targetSequences = targetSequenceSet.sorted()
        let sequence = (records.last?.sequence ?? 0) + 1
        let previousHash = nextChainPreviousHash
        let epochMillis = Int64((now.timeIntervalSince1970 * 1000.0).rounded())

        let redactionPayload = AuditRedactionRecord(
            redactedProjectID: projectID,
            reasonLabel: reasonLabel,
            targetSequences: targetSequences,
            author: actor,
            redactedAtEpochMillis: epochMillis
        )

        guard let redactionRecord = try? AuditHashChain.makeRedactionRecord(
            sequence: sequence,
            recordedAtEpochMillis: epochMillis,
            actor: actor,
            previousHash: previousHash,
            payload: redactionPayload
        ) else {
            return 0
        }

        for i in matchingEntryIndices {
            records[i].entryPayload = nil
            records[i].isRedacted = true
        }
        for j in matchingAnnotationIndices {
            records[j].annotationPayload = nil
            records[j].isRedacted = true
        }
        records.append(redactionRecord)

        rebuildMaterializedEntries()
        auditRevision &+= 1

        if !inMemoryOnly {
            if persistToDisk {
                hasUnpersistedRecords = false
                enqueueAtomicRewriteAllRecords()
            } else {
                hasUnpersistedRecords = true
            }
        }
        return matchingEntryIndices.count
    }

    @discardableResult
    func pruneOldEntries(
        keepingMaxEntries maxEntries: Int,
        actor: AuditActorSnapshot,
        now: Date = Date(),
        persistToDisk: Bool = true
    ) -> Int {
        let keepCount = max(0, maxEntries)
        let entryIndices = records.indices.filter { records[$0].kind == .entry }
        guard entryIndices.count > keepCount else { return 0 }

        let prunedCount = entryIndices.count - keepCount
        let survivingEntryIndices = Array(entryIndices.suffix(keepCount))
        let firstSurvivingIndex = survivingEntryIndices.first ?? records.count
        guard firstSurvivingIndex > 0 else { return 0 }

        let tipRecord = records[firstSurvivingIndex - 1]
        let existingPrunedTotal = records.first(where: { $0.kind == .checkpoint })?
            .checkpointPayload?.prunedEntryCount ?? 0
        let epochMillis = Int64((now.timeIntervalSince1970 * 1000.0).rounded())

        let cpPayload = AuditCheckpointRecord(
            prunedThroughSequence: tipRecord.sequence,
            prunedTipHash: tipRecord.recordHash,
            prunedEntryCount: existingPrunedTotal + prunedCount,
            author: actor,
            checkpointAtEpochMillis: epochMillis
        )

        guard let checkpointRecord = try? AuditHashChain.makeCheckpointRecord(
            sequence: tipRecord.sequence,
            recordedAtEpochMillis: epochMillis,
            actor: actor,
            previousHash: tipRecord.recordHash,
            payload: cpPayload
        ) else {
            return 0
        }

        // 保留幸存记录的原序号与原哈希，仅以检查点锚定裁剪边界
        let survivingSuffix: [ChainedAuditRecord] = firstSurvivingIndex < records.count
            ? Array(records[firstSurvivingIndex...])
            : []

        self.records = [checkpointRecord] + survivingSuffix
        rebuildMaterializedEntries()
        auditRevision &+= 1

        if !inMemoryOnly {
            if persistToDisk {
                hasUnpersistedRecords = false
                enqueueAtomicRewriteAllRecords()
            } else {
                hasUnpersistedRecords = true
            }
        }
        return prunedCount
    }

    func exportEntriesJSON(
        entries subset: [AuditLogEntry]? = nil,
        includeInternalSnapshots: Bool = false
    ) throws -> Data {
        let sourceEntries = subset ?? entries
        let exportedEntries: [AuditLogEntry]
        if includeInternalSnapshots {
            exportedEntries = sourceEntries
        } else {
            exportedEntries = sourceEntries.map { entry in
                var copy = entry
                copy.changes = entry.changes.map { change in
                    var sanitizedChange = change
                    sanitizedChange.beforeJSON = nil
                    sanitizedChange.afterJSON = nil
                    return sanitizedChange
                }
                return copy
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(exportedEntries)
    }

    func flushDiskQueue() {
        ioQueue.sync {}
    }

    // MARK: - 磁盘加载与断尾恢复

    private func loadFromDisk() {
        guard let fileURL else { return }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else {
            cachedFileSizeBytes = 0
            return
        }
        guard let rawBytes = try? Data(contentsOf: fileURL) else { return }
        cachedFileSizeBytes = Int64(rawBytes.count)
        guard !rawBytes.isEmpty else { return }

        let decoder = JSONDecoder()
        var loadedRecords: [ChainedAuditRecord] = []
        var lineStart = 0
        var lastValidEndOffset = 0
        var needTruncate = false
        let totalCount = rawBytes.count

        while lineStart < totalCount {
            if let newlineIdx = rawBytes[lineStart..<totalCount].firstIndex(of: 0x0A) {
                var sliceEnd = newlineIdx
                if sliceEnd > lineStart && rawBytes[sliceEnd - 1] == 0x0D {
                    sliceEnd -= 1
                }
                let lineData = rawBytes[lineStart..<sliceEnd]
                if isAllWhitespace(lineData) {
                    lastValidEndOffset = newlineIdx + 1
                    lineStart = newlineIdx + 1
                    continue
                }

                if let decoded = try? decoder.decode(ChainedAuditRecord.self, from: Data(lineData)) {
                    loadedRecords.append(decoded)
                    lastValidEndOffset = newlineIdx + 1
                    lineStart = newlineIdx + 1
                } else {
                    let remaining = rawBytes[(newlineIdx + 1)..<totalCount]
                    if isAllWhitespace(remaining) {
                        // 最后一行解码失败：视作崩溃断尾，隔离尾部并截断
                        quarantineBytes(Data(rawBytes[lastValidEndOffset..<totalCount]), prefix: "activity-log-torn")
                        needTruncate = true
                        hadTornTailRecovery = true
                        diskRecoveryIssue = "检测到上次异常退出留下的未完成日志行，已自动修复并备份原片段。"
                    } else {
                        // 中间行损坏：隔离整份文件副本，截断至最后一条有效记录以便后续追加不断链
                        quarantineBytes(rawBytes, prefix: "activity-log-corrupt")
                        needTruncate = true
                        hadTornTailRecovery = true
                        diskRecoveryIssue = "操作记录日志检测到局部损坏行，原文件已安全备份至 Backups 目录，已自动恢复前 \(loadedRecords.count) 条有效记录。"
                    }
                    break
                }
            } else {
                // 末尾缺少换行符的残留字节：隔离尾部并截断
                let trailing = rawBytes[lineStart..<totalCount]
                if !isAllWhitespace(trailing) {
                    quarantineBytes(Data(trailing), prefix: "activity-log-torn")
                    needTruncate = true
                    hadTornTailRecovery = true
                    diskRecoveryIssue = "检测到上次异常退出留下的未完成日志行，已自动修复并备份原片段。"
                }
                break
            }
        }

        if needTruncate {
            let validSlice = Data(rawBytes.prefix(lastValidEndOffset))
            try? validSlice.write(to: fileURL, options: [.atomic])
            cachedFileSizeBytes = Int64(validSlice.count)
        }

        self.records = loadedRecords
        rebuildMaterializedEntries()
    }

    private func isAllWhitespace(_ slice: Data.SubSequence) -> Bool {
        slice.allSatisfy { b in
            b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
        }
    }

    private func quarantineBytes(_ data: Data, prefix: String) {
        guard let backupsDirectoryURL else { return }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: backupsDirectoryURL, withIntermediateDirectories: true)
            let stamp = Self.timestampFormatter.string(from: Date())
            var candidate = backupsDirectoryURL.appendingPathComponent("\(prefix)-\(stamp).bin")
            if fileManager.fileExists(atPath: candidate.path) {
                candidate = backupsDirectoryURL.appendingPathComponent(
                    "\(prefix)-\(stamp)-\(UUID().uuidString.prefix(8)).bin"
                )
            }
            try data.write(to: candidate, options: [.atomic])
        } catch {
            // 隔离失败不阻断启动
        }
    }

    // MARK: - 物化索引重建

    private func rebuildMaterializedEntries() {
        var prunedTotal = 0
        var forwardEntries: [AuditLogEntry] = []
        var forwardIndexByID: [UUID: Int] = [:]
        var seqToForwardIndex: [UInt64: Int] = [:]

        for record in records {
            switch record.kind {
            case .checkpoint:
                if let cp = record.checkpointPayload {
                    prunedTotal = cp.prunedEntryCount
                }

            case .entry:
                guard let eid = record.entryID, let source = record.source else { continue }
                let payload = record.entryPayload
                let isRedacted = record.isRedacted || payload == nil
                let materialized = AuditLogEntry(
                    id: eid,
                    sequence: record.sequence,
                    recordedAtEpochMillis: record.recordedAtEpochMillis,
                    actor: record.actor,
                    delegatedActor: record.delegatedActor,
                    source: source,
                    revertedTargetEntryID: record.revertedTargetEntryID,
                    relatedProjectIDs: isRedacted ? [] : (payload?.relatedProjectIDs ?? []),
                    isRedacted: isRedacted,
                    summary: isRedacted ? "涉密案卷历史已脱敏清除" : (payload?.summary ?? source.label),
                    detailNote: isRedacted ? nil : payload?.detailNote,
                    changes: isRedacted ? [] : (payload?.changes ?? []),
                    annotations: [],
                    isRevertedLater: false,
                    recordHash: record.recordHash,
                    previousHash: record.previousHash
                )
                let idx = forwardEntries.count
                forwardEntries.append(materialized)
                forwardIndexByID[eid] = idx
                seqToForwardIndex[record.sequence] = idx

                if !isRedacted,
                   let revertedID = record.revertedTargetEntryID,
                   let targetIdx = forwardIndexByID[revertedID] {
                    forwardEntries[targetIdx].isRevertedLater = true
                }

            case .annotation:
                guard let ann = record.annotationPayload,
                      let targetIdx = forwardIndexByID[ann.targetEntryID],
                      !forwardEntries[targetIdx].isRedacted else {
                    continue
                }
                forwardEntries[targetIdx].annotations.append(ann)

            case .redaction:
                guard let red = record.redactionPayload else { continue }
                for seq in red.targetSequences {
                    if let targetIdx = seqToForwardIndex[seq] {
                        forwardEntries[targetIdx].isRedacted = true
                        forwardEntries[targetIdx].summary = "涉密案卷历史已脱敏清除"
                        forwardEntries[targetIdx].detailNote = nil
                        forwardEntries[targetIdx].relatedProjectIDs = []
                        forwardEntries[targetIdx].changes = []
                        forwardEntries[targetIdx].annotations = []
                    }
                }
            }
        }

        let reversed = Array(forwardEntries.reversed())
        var byID: [UUID: AuditLogEntry] = [:]
        byID.reserveCapacity(reversed.count)
        var byEntity: [UUID: [AuditLogEntry]] = [:]
        var byProject: [UUID: [AuditLogEntry]] = [:]

        for entry in reversed {
            byID[entry.id] = entry
            var seenEntities: Set<UUID> = []
            for change in entry.changes where seenEntities.insert(change.entityID).inserted {
                byEntity[change.entityID, default: []].append(entry)
            }
            var seenProjects: Set<UUID> = []
            for pid in entry.relatedProjectIDs where seenProjects.insert(pid).inserted {
                byProject[pid, default: []].append(entry)
            }
        }

        self.prunedEntryCountTotal = prunedTotal
        self.entries = reversed
        self.entriesByID = byID
        self.entriesByEntityID = byEntity
        self.entriesByProjectID = byProject
    }

    // MARK: - 后台串行磁盘写入

    private func enqueueAppendRecord(_ record: ChainedAuditRecord) {
        guard let fileURL else { return }
        let encoder = AuditHashChain.makeCanonicalEncoder()
        guard var lineData = try? encoder.encode(record) else { return }
        lineData.append(0x0A)
        cachedFileSizeBytes += Int64(lineData.count)

        let bytesToAppend = lineData
        ioQueue.async {
            let fileManager = FileManager.default
            let dirURL = fileURL.deletingLastPathComponent()
            try? fileManager.createDirectory(at: dirURL, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: fileURL.path) {
                try? bytesToAppend.write(to: fileURL, options: [.atomic])
                return
            }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: bytesToAppend)
            }
        }
    }

    private func enqueueAtomicRewriteAllRecords() {
        guard let fileURL else { return }
        let encoder = AuditHashChain.makeCanonicalEncoder()
        var buffer = Data()
        for record in records {
            if let lineData = try? encoder.encode(record) {
                buffer.append(lineData)
                buffer.append(0x0A)
            }
        }
        cachedFileSizeBytes = Int64(buffer.count)

        let snapshotBytes = buffer
        ioQueue.async {
            let fileManager = FileManager.default
            let dirURL = fileURL.deletingLastPathComponent()
            try? fileManager.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try? snapshotBytes.write(to: fileURL, options: [.atomic])
        }
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}
