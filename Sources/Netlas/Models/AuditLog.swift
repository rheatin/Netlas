import Foundation
import CryptoKit

/// 审计变动涉及的实体类别。
enum AuditEntityType: String, Codable, CaseIterable, Sendable {
    case project
    case node
    case person
    case personRelation
    case nodeLink
    case caseGroup
    case alert
    case workspace

    func displayName(vocabulary: DomainVocabulary = WorkspaceTemplate.legal.vocabulary) -> String {
        switch self {
        case .project: return vocabulary.projectNoun
        case .node: return "节点"
        case .person: return "人员"
        case .personRelation: return "人员关系"
        case .nodeLink: return "关联连线"
        case .caseGroup: return "聚焦\(vocabulary.projectNoun)组"
        case .alert: return "联动提醒"
        case .workspace: return "工作区"
        }
    }

    var systemImage: String {
        switch self {
        case .project: return "folder.fill"
        case .node: return "diamond.fill"
        case .person: return "person.fill"
        case .personRelation: return "person.2.wave.2.fill"
        case .nodeLink: return "link"
        case .caseGroup: return "rectangle.stack.fill"
        case .alert: return "bell.badge.fill"
        case .workspace: return "square.grid.2x2.fill"
        }
    }
}

/// 实体的变更类型（新建 / 修改 / 删除）。
enum AuditChangeKind: String, Codable, CaseIterable, Sendable {
    case created
    case updated
    case deleted

    var label: String {
        switch self {
        case .created: return "新建"
        case .updated: return "修改"
        case .deleted: return "删除"
        }
    }

    var systemImage: String {
        switch self {
        case .created: return "plus.circle.fill"
        case .updated: return "pencil.circle.fill"
        case .deleted: return "minus.circle.fill"
        }
    }
}

/// 触发审计记录的业务操作来源。
enum AuditActionSource: String, Codable, CaseIterable, Sendable {
    case createProject
    case editProject
    case swapPartySides
    case archiveProject
    case unarchiveProject
    case deleteProject

    case createNode
    case createChildNode
    case editNode
    case rescheduleNode
    case setNodeStatus
    case batchSetStatus
    case batchShiftDates
    case batchDeleteNodes
    case generateInstallments
    case deleteNode

    case checklistChange
    case reminderChange
    case attachmentChange
    case documentLinkChange

    case createPerson
    case editPerson
    case mergePerson
    case deletePerson
    case createRelation
    case deleteRelation

    case createNodeLink
    case editNodeLink
    case deleteNodeLink
    case resolveAlert

    case saveCaseGroup
    case deleteCaseGroup
    case switchTemplate

    case importLedger
    case importBackup
    case aiDocumentIngest
    case loadDemo
    case resetWorkspace

    case undo
    case redo
    case selectiveRevert

    case schemaMigration
    case safetyRecoveryBaseline

    var label: String {
        switch self {
        case .createProject: return "新建案件/项目"
        case .editProject: return "编辑案件/项目"
        case .swapPartySides: return "互换我方/对方阵营"
        case .archiveProject: return "结案归档"
        case .unarchiveProject: return "恢复在办"
        case .deleteProject: return "删除案件/项目"
        case .createNode: return "新建节点"
        case .createChildNode: return "新建子节点"
        case .editNode: return "编辑节点"
        case .rescheduleNode: return "调整排期"
        case .setNodeStatus: return "变更状态"
        case .batchSetStatus: return "批量改状态"
        case .batchShiftDates: return "批量顺延排期"
        case .batchDeleteNodes: return "批量删除节点"
        case .generateInstallments: return "生成分期履行"
        case .deleteNode: return "删除节点"
        case .checklistChange: return "核对清单变动"
        case .reminderChange: return "提醒规则变动"
        case .attachmentChange: return "卷宗附件变动"
        case .documentLinkChange: return "文档外链变动"
        case .createPerson: return "新建人员"
        case .editPerson: return "编辑人员"
        case .mergePerson: return "合并重复人员"
        case .deletePerson: return "删除人员"
        case .createRelation: return "建立人员关系"
        case .deleteRelation: return "移除人员关系"
        case .createNodeLink: return "建立关联连线"
        case .editNodeLink: return "编辑关联连线"
        case .deleteNodeLink: return "移除关联连线"
        case .resolveAlert: return "处理联动提醒"
        case .saveCaseGroup: return "保存聚焦案件组"
        case .deleteCaseGroup: return "删除聚焦案件组"
        case .switchTemplate: return "切换行业模板"
        case .importLedger: return "导入案件台账"
        case .importBackup: return "导入备份恢复"
        case .aiDocumentIngest: return "AI 智能识别入库"
        case .loadDemo: return "载入示范数据"
        case .resetWorkspace: return "重置为空白工作区"
        case .undo: return "撤销操作"
        case .redo: return "重做操作"
        case .selectiveRevert: return "选择性还原"
        case .schemaMigration: return "数据结构迁移"
        case .safetyRecoveryBaseline: return "安全基线快照"
        }
    }

    var systemImage: String {
        switch self {
        case .createProject, .createNode, .createChildNode, .createPerson, .createRelation, .createNodeLink, .saveCaseGroup:
            return "plus.circle"
        case .editProject, .editNode, .editPerson, .editNodeLink:
            return "pencil"
        case .mergePerson:
            return "arrow.triangle.merge"
        case .swapPartySides:
            return "arrow.left.arrow.right"
        case .archiveProject:
            return "archivebox"
        case .unarchiveProject:
            return "tray.and.arrow.up"
        case .deleteProject, .deleteNode, .batchDeleteNodes, .deletePerson, .deleteRelation, .deleteNodeLink, .deleteCaseGroup:
            return "trash"
        case .rescheduleNode, .batchShiftDates:
            return "calendar.badge.clock"
        case .setNodeStatus, .batchSetStatus:
            return "checkmark.circle"
        case .generateInstallments:
            return "calendar.badge.plus"
        case .checklistChange:
            return "checklist"
        case .reminderChange:
            return "bell"
        case .attachmentChange:
            return "paperclip"
        case .documentLinkChange:
            return "link"
        case .resolveAlert:
            return "bell.badge"
        case .switchTemplate:
            return "square.grid.2x2"
        case .importLedger, .importBackup:
            return "square.and.arrow.down"
        case .aiDocumentIngest:
            return "sparkles"
        case .loadDemo, .resetWorkspace:
            return "arrow.triangle.2.circlepath"
        case .undo:
            return "arrow.uturn.backward"
        case .redo:
            return "arrow.uturn.forward"
        case .selectiveRevert:
            return "clock.arrow.circlepath"
        case .schemaMigration, .safetyRecoveryBaseline:
            return "shield.checkered"
        }
    }

    var isBulkWorkspaceReplace: Bool {
        switch self {
        case .importLedger, .importBackup, .loadDemo, .resetWorkspace, .schemaMigration, .safetyRecoveryBaseline:
            return true
        default:
            return false
        }
    }
}

/// 单个字段的变更明细。
struct AuditFieldChange: Codable, Equatable, Hashable, Sendable {
    var fieldKey: String
    var fieldLabel: String
    var oldValue: String?
    var newValue: String?
    var isCriticalRiskField: Bool
    var isSecondarySystemDetail: Bool

    init(
        fieldKey: String,
        fieldLabel: String,
        oldValue: String? = nil,
        newValue: String? = nil,
        isCriticalRiskField: Bool = false,
        isSecondarySystemDetail: Bool = false
    ) {
        self.fieldKey = fieldKey
        self.fieldLabel = fieldLabel
        self.oldValue = oldValue
        self.newValue = newValue
        self.isCriticalRiskField = isCriticalRiskField
        self.isSecondarySystemDetail = isSecondarySystemDetail
    }
}

/// 单个实体的变更记录（含语义字段差异与可还原 JSON 快照）。
struct AuditEntityChange: Identifiable, Codable, Equatable, Sendable {
    var id: String { "\(entityType.rawValue):\(entityID.uuidString)" }
    var entityType: AuditEntityType
    var entityID: UUID
    var changeKind: AuditChangeKind
    var entityTitleSnapshot: String
    var projectNameSnapshot: String?
    var relatedProjectIDs: [UUID]
    var isStatutoryRisk: Bool
    var fieldChanges: [AuditFieldChange]
    var beforeJSON: String?
    var afterJSON: String?

    init(
        entityType: AuditEntityType,
        entityID: UUID,
        changeKind: AuditChangeKind,
        entityTitleSnapshot: String,
        projectNameSnapshot: String? = nil,
        relatedProjectIDs: [UUID] = [],
        isStatutoryRisk: Bool = false,
        fieldChanges: [AuditFieldChange] = [],
        beforeJSON: String? = nil,
        afterJSON: String? = nil
    ) {
        self.entityType = entityType
        self.entityID = entityID
        self.changeKind = changeKind
        self.entityTitleSnapshot = entityTitleSnapshot
        self.projectNameSnapshot = projectNameSnapshot
        self.relatedProjectIDs = relatedProjectIDs
        self.isStatutoryRisk = isStatutoryRisk
        self.fieldChanges = fieldChanges
        self.beforeJSON = beforeJSON
        self.afterJSON = afterJSON
    }
}

// MARK: - 两级加盐哈希链记录（ChainedAuditRecord）

enum AuditRecordKind: String, Codable, Sendable {
    case entry
    case annotation
    case redaction
    case checkpoint
}

/// `.entry` 记录的内层载荷：含 16 字节随机盐，整包参与 `payloadCommitment`；脱敏时整包置 nil 且不破坏外链。
struct AuditEntryPayload: Codable, Equatable, Sendable {
    var redactionSaltHex: String
    var summary: String
    var detailNote: String?
    var relatedProjectIDs: [UUID]
    var changes: [AuditEntityChange]

    init(
        redactionSaltHex: String = AuditEntryPayload.generateSaltHex(),
        summary: String,
        detailNote: String? = nil,
        relatedProjectIDs: [UUID],
        changes: [AuditEntityChange]
    ) {
        self.redactionSaltHex = redactionSaltHex
        self.summary = summary
        self.detailNote = detailNote
        self.relatedProjectIDs = Array(Set(relatedProjectIDs)).sorted(by: uuidLessThan)
        self.changes = changes
    }

    static func generateSaltHex() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        var rng = SystemRandomNumberGenerator()
        for idx in bytes.indices {
            bytes[idx] = UInt8.random(in: 0...UInt8.max, using: &rng)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// 事后补充批注记录（append-only，不修改原 `.entry` 哈希；含随机盐以支持整案脱敏清除）。
struct AuditAnnotationRecord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var targetEntryID: UUID
    var targetSequence: UInt64
    var note: String
    var author: AuditActorSnapshot
    var annotatedAtEpochMillis: Int64
    var redactionSaltHex: String

    var annotatedAt: Date {
        Date(timeIntervalSince1970: Double(annotatedAtEpochMillis) / 1000.0)
    }

    init(
        id: UUID = UUID(),
        targetEntryID: UUID,
        targetSequence: UInt64,
        note: String,
        author: AuditActorSnapshot,
        annotatedAtEpochMillis: Int64,
        redactionSaltHex: String = AuditEntryPayload.generateSaltHex()
    ) {
        self.id = id
        self.targetEntryID = targetEntryID
        self.targetSequence = targetSequence
        self.note = note
        self.author = author
        self.annotatedAtEpochMillis = annotatedAtEpochMillis
        self.redactionSaltHex = redactionSaltHex
    }

    private enum CodingKeys: String, CodingKey {
        case id, targetEntryID, targetSequence, note, author, annotatedAtEpochMillis, redactionSaltHex
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.targetEntryID = try container.decode(UUID.self, forKey: .targetEntryID)
        self.targetSequence = try container.decode(UInt64.self, forKey: .targetSequence)
        self.note = try container.decode(String.self, forKey: .note)
        self.author = try container.decode(AuditActorSnapshot.self, forKey: .author)
        self.annotatedAtEpochMillis = try container.decode(Int64.self, forKey: .annotatedAtEpochMillis)
        self.redactionSaltHex = try container.decodeIfPresent(String.self, forKey: .redactionSaltHex) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(targetEntryID, forKey: .targetEntryID)
        try container.encode(targetSequence, forKey: .targetSequence)
        try container.encode(note, forKey: .note)
        try container.encode(author, forKey: .author)
        try container.encode(annotatedAtEpochMillis, forKey: .annotatedAtEpochMillis)
        if !redactionSaltHex.isEmpty {
            try container.encode(redactionSaltHex, forKey: .redactionSaltHex)
        }
    }
}

/// 脱敏清除授权记录：必须出现在被脱敏 `.entry` 之后且自身通过哈希校验。
struct AuditRedactionRecord: Codable, Equatable, Sendable {
    var redactedProjectID: UUID?
    var reasonLabel: String
    var targetSequences: [UInt64]
    var author: AuditActorSnapshot
    var redactedAtEpochMillis: Int64

    init(
        redactedProjectID: UUID? = nil,
        reasonLabel: String = "涉密案卷历史脱敏清除",
        targetSequences: [UInt64],
        author: AuditActorSnapshot,
        redactedAtEpochMillis: Int64
    ) {
        self.redactedProjectID = redactedProjectID
        self.reasonLabel = reasonLabel
        self.targetSequences = targetSequences.sorted()
        self.author = author
        self.redactedAtEpochMillis = redactedAtEpochMillis
    }
}

/// 历史裁剪检查点记录：锚定被裁剪前缀的最后序号与哈希。
struct AuditCheckpointRecord: Codable, Equatable, Sendable {
    var prunedThroughSequence: UInt64
    var prunedTipHash: String
    var prunedEntryCount: Int
    var author: AuditActorSnapshot
    var checkpointAtEpochMillis: Int64

    init(
        prunedThroughSequence: UInt64,
        prunedTipHash: String,
        prunedEntryCount: Int,
        author: AuditActorSnapshot,
        checkpointAtEpochMillis: Int64
    ) {
        self.prunedThroughSequence = prunedThroughSequence
        self.prunedTipHash = prunedTipHash
        self.prunedEntryCount = prunedEntryCount
        self.author = author
        self.checkpointAtEpochMillis = checkpointAtEpochMillis
    }
}

/// 写入 `activity-log.jsonl` 的单行加密链记录。
struct ChainedAuditRecord: Codable, Equatable, Sendable {
    var formatVersion: Int
    var sequence: UInt64
    var kind: AuditRecordKind
    var entryID: UUID?
    var recordedAtEpochMillis: Int64
    var actor: AuditActorSnapshot
    var delegatedActor: AuditDelegatedActorSnapshot?
    var source: AuditActionSource?
    var revertedTargetEntryID: UUID?
    var isRedacted: Bool
    var payloadCommitment: String
    var previousHash: String
    var recordHash: String

    var entryPayload: AuditEntryPayload?
    var annotationPayload: AuditAnnotationRecord?
    var redactionPayload: AuditRedactionRecord?
    var checkpointPayload: AuditCheckpointRecord?

    init(
        formatVersion: Int = 1,
        sequence: UInt64,
        kind: AuditRecordKind,
        entryID: UUID? = nil,
        recordedAtEpochMillis: Int64,
        actor: AuditActorSnapshot,
        delegatedActor: AuditDelegatedActorSnapshot? = nil,
        source: AuditActionSource? = nil,
        revertedTargetEntryID: UUID? = nil,
        isRedacted: Bool = false,
        payloadCommitment: String,
        previousHash: String,
        recordHash: String,
        entryPayload: AuditEntryPayload? = nil,
        annotationPayload: AuditAnnotationRecord? = nil,
        redactionPayload: AuditRedactionRecord? = nil,
        checkpointPayload: AuditCheckpointRecord? = nil
    ) {
        self.formatVersion = formatVersion
        self.sequence = sequence
        self.kind = kind
        self.entryID = entryID
        self.recordedAtEpochMillis = recordedAtEpochMillis
        self.actor = actor
        self.delegatedActor = delegatedActor
        self.source = source
        self.revertedTargetEntryID = revertedTargetEntryID
        self.isRedacted = isRedacted
        self.payloadCommitment = payloadCommitment
        self.previousHash = previousHash
        self.recordHash = recordHash
        self.entryPayload = entryPayload
        self.annotationPayload = annotationPayload
        self.redactionPayload = redactionPayload
        self.checkpointPayload = checkpointPayload
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, sequence, kind, entryID, recordedAtEpochMillis
        case actor, delegatedActor, source, revertedTargetEntryID, isRedacted
        case payloadCommitment, previousHash, recordHash
        case entryPayload, annotationPayload, redactionPayload, checkpointPayload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        self.sequence = try container.decode(UInt64.self, forKey: .sequence)
        self.kind = try container.decode(AuditRecordKind.self, forKey: .kind)
        self.entryID = try container.decodeIfPresent(UUID.self, forKey: .entryID)
        self.recordedAtEpochMillis = try container.decode(Int64.self, forKey: .recordedAtEpochMillis)
        self.actor = try container.decode(AuditActorSnapshot.self, forKey: .actor)
        self.delegatedActor = try container.decodeIfPresent(AuditDelegatedActorSnapshot.self, forKey: .delegatedActor)
        self.source = container.decodeOptionalEnum(AuditActionSource.self, forKey: .source)
        self.revertedTargetEntryID = try container.decodeIfPresent(UUID.self, forKey: .revertedTargetEntryID)
        self.isRedacted = try container.decodeIfPresent(Bool.self, forKey: .isRedacted) ?? false
        self.payloadCommitment = try container.decode(String.self, forKey: .payloadCommitment)
        self.previousHash = try container.decode(String.self, forKey: .previousHash)
        self.recordHash = try container.decode(String.self, forKey: .recordHash)
        self.entryPayload = try container.decodeIfPresent(AuditEntryPayload.self, forKey: .entryPayload)
        self.annotationPayload = try container.decodeIfPresent(AuditAnnotationRecord.self, forKey: .annotationPayload)
        self.redactionPayload = try container.decodeIfPresent(AuditRedactionRecord.self, forKey: .redactionPayload)
        self.checkpointPayload = try container.decodeIfPresent(AuditCheckpointRecord.self, forKey: .checkpointPayload)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(formatVersion, forKey: .formatVersion)
        try container.encode(sequence, forKey: .sequence)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(entryID, forKey: .entryID)
        try container.encode(recordedAtEpochMillis, forKey: .recordedAtEpochMillis)
        try container.encode(actor, forKey: .actor)
        try container.encodeIfPresent(delegatedActor, forKey: .delegatedActor)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encodeIfPresent(revertedTargetEntryID, forKey: .revertedTargetEntryID)
        try container.encode(isRedacted, forKey: .isRedacted)
        try container.encode(payloadCommitment, forKey: .payloadCommitment)
        try container.encode(previousHash, forKey: .previousHash)
        try container.encode(recordHash, forKey: .recordHash)
        try container.encodeIfPresent(entryPayload, forKey: .entryPayload)
        try container.encodeIfPresent(annotationPayload, forKey: .annotationPayload)
        try container.encodeIfPresent(redactionPayload, forKey: .redactionPayload)
        try container.encodeIfPresent(checkpointPayload, forKey: .checkpointPayload)
    }
}

/// 哈希链校验结果。
struct AuditChainVerificationResult: Equatable, Sendable {
    var isValid: Bool
    var verifiedRecordCount: Int
    var activeEntryCount: Int
    var redactedEntryCount: Int
    var prunedThroughSequence: UInt64?
    var firstBrokenSequence: UInt64?
    var failureReason: String?
}

/// 确定性哈希链构造与校验器（无 Date / Double / Dictionary，sortedKeys JSON 字节严格可复现）。
enum AuditHashChain {
    static let currentFormatVersion = 1
    static let genesisPreviousHash = "GENESIS"

    private static let payloadDomainSeparator = Data("netlas.audit.payload.v1\0".utf8)

    static func makeCanonicalEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func computePayloadCommitment<Payload: Encodable>(_ payload: Payload) throws -> String {
        let encoder = makeCanonicalEncoder()
        let canonicalPayloadBytes = try encoder.encode(payload)
        var buffer = Data()
        buffer.reserveCapacity(payloadDomainSeparator.count + canonicalPayloadBytes.count)
        buffer.append(payloadDomainSeparator)
        buffer.append(canonicalPayloadBytes)
        return sha256Hex(buffer)
    }

    static func computeRecordHash(
        formatVersion: Int,
        sequence: UInt64,
        kind: AuditRecordKind,
        entryID: UUID?,
        recordedAtEpochMillis: Int64,
        actor: AuditActorSnapshot,
        delegatedActor: AuditDelegatedActorSnapshot? = nil,
        source: AuditActionSource?,
        revertedTargetEntryID: UUID?,
        payloadCommitment: String,
        previousHash: String
    ) throws -> String {
        let encoder = makeCanonicalEncoder()
        let actorBytes = try encoder.encode(actor)
        let actorCanonicalJSON = String(decoding: actorBytes, as: UTF8.self)
        var header = "netlas.audit.record.v1|\(formatVersion)|\(sequence)|\(kind.rawValue)|\(entryID?.uuidString ?? "")|\(recordedAtEpochMillis)|\(actorCanonicalJSON)|\(source?.rawValue ?? "")|\(revertedTargetEntryID?.uuidString ?? "")|\(payloadCommitment)|\(previousHash)"
        if let delegatedActor {
            let delegatedBytes = try encoder.encode(delegatedActor)
            let delegatedCanonicalJSON = String(decoding: delegatedBytes, as: UTF8.self)
            header += "|\(delegatedCanonicalJSON)"
        }
        return sha256Hex(Data(header.utf8))
    }

    static func makeEntryRecord(
        sequence: UInt64,
        entryID: UUID,
        recordedAtEpochMillis: Int64,
        actor: AuditActorSnapshot,
        delegatedActor: AuditDelegatedActorSnapshot? = nil,
        source: AuditActionSource,
        revertedTargetEntryID: UUID? = nil,
        previousHash: String,
        payload: AuditEntryPayload
    ) throws -> ChainedAuditRecord {
        let commitment = try computePayloadCommitment(payload)
        let recordHash = try computeRecordHash(
            formatVersion: currentFormatVersion,
            sequence: sequence,
            kind: .entry,
            entryID: entryID,
            recordedAtEpochMillis: recordedAtEpochMillis,
            actor: actor,
            delegatedActor: delegatedActor,
            source: source,
            revertedTargetEntryID: revertedTargetEntryID,
            payloadCommitment: commitment,
            previousHash: previousHash
        )
        return ChainedAuditRecord(
            formatVersion: currentFormatVersion,
            sequence: sequence,
            kind: .entry,
            entryID: entryID,
            recordedAtEpochMillis: recordedAtEpochMillis,
            actor: actor,
            delegatedActor: delegatedActor,
            source: source,
            revertedTargetEntryID: revertedTargetEntryID,
            isRedacted: false,
            payloadCommitment: commitment,
            previousHash: previousHash,
            recordHash: recordHash,
            entryPayload: payload
        )
    }

    static func makeAnnotationRecord(
        sequence: UInt64,
        recordedAtEpochMillis: Int64,
        actor: AuditActorSnapshot,
        previousHash: String,
        payload: AuditAnnotationRecord
    ) throws -> ChainedAuditRecord {
        let commitment = try computePayloadCommitment(payload)
        let recordHash = try computeRecordHash(
            formatVersion: currentFormatVersion,
            sequence: sequence,
            kind: .annotation,
            entryID: payload.targetEntryID,
            recordedAtEpochMillis: recordedAtEpochMillis,
            actor: actor,
            source: nil,
            revertedTargetEntryID: nil,
            payloadCommitment: commitment,
            previousHash: previousHash
        )
        return ChainedAuditRecord(
            formatVersion: currentFormatVersion,
            sequence: sequence,
            kind: .annotation,
            entryID: payload.targetEntryID,
            recordedAtEpochMillis: recordedAtEpochMillis,
            actor: actor,
            source: nil,
            revertedTargetEntryID: nil,
            isRedacted: false,
            payloadCommitment: commitment,
            previousHash: previousHash,
            recordHash: recordHash,
            annotationPayload: payload
        )
    }

    static func makeRedactionRecord(
        sequence: UInt64,
        recordedAtEpochMillis: Int64,
        actor: AuditActorSnapshot,
        previousHash: String,
        payload: AuditRedactionRecord
    ) throws -> ChainedAuditRecord {
        let commitment = try computePayloadCommitment(payload)
        let recordHash = try computeRecordHash(
            formatVersion: currentFormatVersion,
            sequence: sequence,
            kind: .redaction,
            entryID: nil,
            recordedAtEpochMillis: recordedAtEpochMillis,
            actor: actor,
            source: nil,
            revertedTargetEntryID: nil,
            payloadCommitment: commitment,
            previousHash: previousHash
        )
        return ChainedAuditRecord(
            formatVersion: currentFormatVersion,
            sequence: sequence,
            kind: .redaction,
            entryID: nil,
            recordedAtEpochMillis: recordedAtEpochMillis,
            actor: actor,
            source: nil,
            revertedTargetEntryID: nil,
            isRedacted: false,
            payloadCommitment: commitment,
            previousHash: previousHash,
            recordHash: recordHash,
            redactionPayload: payload
        )
    }

    static func makeCheckpointRecord(
        sequence: UInt64,
        recordedAtEpochMillis: Int64,
        actor: AuditActorSnapshot,
        previousHash: String,
        payload: AuditCheckpointRecord
    ) throws -> ChainedAuditRecord {
        let commitment = try computePayloadCommitment(payload)
        let recordHash = try computeRecordHash(
            formatVersion: currentFormatVersion,
            sequence: sequence,
            kind: .checkpoint,
            entryID: nil,
            recordedAtEpochMillis: recordedAtEpochMillis,
            actor: actor,
            source: nil,
            revertedTargetEntryID: nil,
            payloadCommitment: commitment,
            previousHash: previousHash
        )
        return ChainedAuditRecord(
            formatVersion: currentFormatVersion,
            sequence: sequence,
            kind: .checkpoint,
            entryID: nil,
            recordedAtEpochMillis: recordedAtEpochMillis,
            actor: actor,
            source: nil,
            revertedTargetEntryID: nil,
            isRedacted: false,
            payloadCommitment: commitment,
            previousHash: previousHash,
            recordHash: recordHash,
            checkpointPayload: payload
        )
    }

    /// 校验整条加密审计日志链的连续性、载荷承诺与脱敏授权。
    static func verify(records: [ChainedAuditRecord]) -> AuditChainVerificationResult {
        guard !records.isEmpty else {
            return AuditChainVerificationResult(
                isValid: true,
                verifiedRecordCount: 0,
                activeEntryCount: 0,
                redactedEntryCount: 0,
                prunedThroughSequence: nil,
                firstBrokenSequence: nil,
                failureReason: nil
            )
        }

        var expectedSequence: UInt64 = 1
        var expectedPrevHash = genesisPreviousHash
        var activeEntryCount = 0
        var redactedEntryCount = 0
        var prunedThroughSequence: UInt64?
        var pendingUnredactedMissingPayloadSequences: Set<UInt64> = []

        func fail(at seq: UInt64, verifiedCount: Int, reason: String) -> AuditChainVerificationResult {
            AuditChainVerificationResult(
                isValid: false,
                verifiedRecordCount: verifiedCount,
                activeEntryCount: activeEntryCount,
                redactedEntryCount: redactedEntryCount,
                prunedThroughSequence: prunedThroughSequence,
                firstBrokenSequence: seq,
                failureReason: reason
            )
        }

        for (index, record) in records.enumerated() {
            if record.formatVersion != currentFormatVersion {
                return fail(
                    at: record.sequence,
                    verifiedCount: index,
                    reason: "不支持的审计记录格式版本 v\(record.formatVersion)"
                )
            }

            if index == 0 {
                if record.kind == .checkpoint {
                    guard let cp = record.checkpointPayload else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "检查点记录缺少载荷")
                    }
                    guard record.sequence == cp.prunedThroughSequence else {
                        return fail(
                            at: record.sequence,
                            verifiedCount: index,
                            reason: "检查点序号与 prunedThroughSequence 不一致"
                        )
                    }
                    guard record.previousHash == cp.prunedTipHash else {
                        return fail(
                            at: record.sequence,
                            verifiedCount: index,
                            reason: "检查点前置哈希与 prunedTipHash 不一致"
                        )
                    }
                    prunedThroughSequence = cp.prunedThroughSequence
                } else {
                    guard record.sequence == expectedSequence else {
                        return fail(
                            at: record.sequence,
                            verifiedCount: index,
                            reason: "首条审计记录序号应为 \(expectedSequence)，实际为 \(record.sequence)"
                        )
                    }
                    guard record.previousHash == expectedPrevHash else {
                        return fail(
                            at: record.sequence,
                            verifiedCount: index,
                            reason: "首条审计记录前置哈希应为 GENESIS"
                        )
                    }
                }
            } else {
                if record.kind == .checkpoint {
                    return fail(
                        at: record.sequence,
                        verifiedCount: index,
                        reason: "检查点记录只能位于日志首条"
                    )
                }
                guard record.sequence == expectedSequence else {
                    return fail(
                        at: record.sequence,
                        verifiedCount: index,
                        reason: "审计链序号断裂：期望 \(expectedSequence)，实际为 \(record.sequence)"
                    )
                }
                guard record.previousHash == expectedPrevHash else {
                    return fail(
                        at: record.sequence,
                        verifiedCount: index,
                        reason: "审计链前置哈希断裂（序号 \(record.sequence)）"
                    )
                }
            }

            // 校验载荷类别与承诺哈希
            switch record.kind {
            case .entry:
                guard record.entryID != nil,
                      record.source != nil,
                      record.annotationPayload == nil,
                      record.redactionPayload == nil,
                      record.checkpointPayload == nil else {
                    return fail(at: record.sequence, verifiedCount: index, reason: "条目记录结构不完整（序号 \(record.sequence)）")
                }
                if record.isRedacted {
                    guard record.entryPayload == nil else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "已脱敏条目仍包含明文载荷（序号 \(record.sequence)）")
                    }
                    guard isHex64(record.payloadCommitment) else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "已脱敏条目缺少合法载荷承诺哈希（序号 \(record.sequence)）")
                    }
                    pendingUnredactedMissingPayloadSequences.insert(record.sequence)
                    redactedEntryCount += 1
                } else {
                    guard let payload = record.entryPayload else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "条目缺少载荷（序号 \(record.sequence)）")
                    }
                    guard let recomputed = try? computePayloadCommitment(payload),
                          recomputed == record.payloadCommitment else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "条目载荷已被篡改（序号 \(record.sequence)）")
                    }
                    activeEntryCount += 1
                }

            case .annotation:
                guard record.entryPayload == nil,
                      record.redactionPayload == nil,
                      record.checkpointPayload == nil else {
                    return fail(at: record.sequence, verifiedCount: index, reason: "批注记录结构不完整（序号 \(record.sequence)）")
                }
                if record.isRedacted {
                    guard record.annotationPayload == nil else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "已脱敏批注仍包含明文载荷（序号 \(record.sequence)）")
                    }
                    guard isHex64(record.payloadCommitment) else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "已脱敏批注缺少合法载荷承诺哈希（序号 \(record.sequence)）")
                    }
                    pendingUnredactedMissingPayloadSequences.insert(record.sequence)
                } else {
                    guard let payload = record.annotationPayload else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "批注记录结构不完整（序号 \(record.sequence)）")
                    }
                    guard let recomputed = try? computePayloadCommitment(payload),
                          recomputed == record.payloadCommitment else {
                        return fail(at: record.sequence, verifiedCount: index, reason: "批注载荷已被篡改（序号 \(record.sequence)）")
                    }
                }

            case .redaction:
                guard !record.isRedacted,
                      let payload = record.redactionPayload,
                      record.entryPayload == nil,
                      record.annotationPayload == nil,
                      record.checkpointPayload == nil else {
                    return fail(at: record.sequence, verifiedCount: index, reason: "脱敏记录结构不完整（序号 \(record.sequence)）")
                }
                guard let recomputed = try? computePayloadCommitment(payload),
                      recomputed == record.payloadCommitment else {
                    return fail(at: record.sequence, verifiedCount: index, reason: "脱敏载荷已被篡改（序号 \(record.sequence)）")
                }
                for targetSeq in payload.targetSequences where targetSeq < record.sequence {
                    if let prunedThroughSequence, targetSeq <= prunedThroughSequence {
                        continue
                    }
                    pendingUnredactedMissingPayloadSequences.remove(targetSeq)
                }

            case .checkpoint:
                guard !record.isRedacted,
                      let payload = record.checkpointPayload,
                      record.entryPayload == nil,
                      record.annotationPayload == nil,
                      record.redactionPayload == nil else {
                    return fail(at: record.sequence, verifiedCount: index, reason: "检查点记录结构不完整（序号 \(record.sequence)）")
                }
                guard let recomputed = try? computePayloadCommitment(payload),
                      recomputed == record.payloadCommitment else {
                    return fail(at: record.sequence, verifiedCount: index, reason: "检查点载荷已被篡改（序号 \(record.sequence)）")
                }
            }

            // 校验外层记录哈希
            guard let recomputedRecordHash = try? computeRecordHash(
                formatVersion: record.formatVersion,
                sequence: record.sequence,
                kind: record.kind,
                entryID: record.entryID,
                recordedAtEpochMillis: record.recordedAtEpochMillis,
                actor: record.actor,
                delegatedActor: record.delegatedActor,
                source: record.source,
                revertedTargetEntryID: record.revertedTargetEntryID,
                payloadCommitment: record.payloadCommitment,
                previousHash: record.previousHash
            ), recomputedRecordHash == record.recordHash else {
                return fail(
                    at: record.sequence,
                    verifiedCount: index,
                    reason: "审计记录哈希校验失败（序号 \(record.sequence)）"
                )
            }

            expectedSequence = record.sequence &+ 1
            if index == 0, record.kind == .checkpoint, let cp = record.checkpointPayload {
                expectedPrevHash = cp.prunedTipHash
            } else {
                expectedPrevHash = record.recordHash
            }
        }

        if let unauthorizedSeq = pendingUnredactedMissingPayloadSequences.min() {
            return fail(
                at: unauthorizedSeq,
                verifiedCount: records.count,
                reason: "存在未经后续脱敏授权记录确认的空载荷条目（序号 \(unauthorizedSeq)）"
            )
        }

        return AuditChainVerificationResult(
            isValid: true,
            verifiedRecordCount: records.count,
            activeEntryCount: activeEntryCount,
            redactedEntryCount: redactedEntryCount,
            prunedThroughSequence: prunedThroughSequence,
            firstBrokenSequence: nil,
            failureReason: nil
        )
    }

    private static func isHex64(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
        }
    }
}

/// 供界面直接消费的物化审计条目（已合并批注、脱敏与后续还原标记）。
struct AuditLogEntry: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var sequence: UInt64
    var recordedAtEpochMillis: Int64
    var recordedAt: Date {
        Date(timeIntervalSince1970: Double(recordedAtEpochMillis) / 1000.0)
    }
    var actor: AuditActorSnapshot
    var delegatedActor: AuditDelegatedActorSnapshot? = nil
    var source: AuditActionSource
    var revertedTargetEntryID: UUID?
    var relatedProjectIDs: [UUID]
    var isRedacted: Bool
    var summary: String
    var detailNote: String?
    var changes: [AuditEntityChange]
    var annotations: [AuditAnnotationRecord]
    var isRevertedLater: Bool
    var recordHash: String
    var previousHash: String

    var hasStatutoryRisk: Bool {
        changes.contains { change in
            change.isStatutoryRisk || change.fieldChanges.contains(where: \.isCriticalRiskField)
        }
    }

    var canAttemptRevert: Bool {
        !isRedacted
            && !source.isBulkWorkspaceReplace
            && changes.contains { $0.beforeJSON != nil || $0.afterJSON != nil }
    }

    private func isSystemSideEffect(_ change: AuditEntityChange) -> Bool {
        if change.entityType == .alert && source != .resolveAlert {
            return true
        }
        if change.changeKind == .updated,
           !change.fieldChanges.isEmpty,
           change.fieldChanges.allSatisfy(\.isSecondarySystemDetail),
           source != .reminderChange {
            return true
        }
        return false
    }

    var primaryChanges: [AuditEntityChange] {
        changes.filter { !isSystemSideEffect($0) }
    }

    var systemSideEffectChanges: [AuditEntityChange] {
        changes.filter { isSystemSideEffect($0) }
    }
}
