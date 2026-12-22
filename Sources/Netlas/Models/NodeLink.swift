import Foundation
import SwiftUI

/// 节点间关联类型：只有 `.dependency` 强制要求无环（DAG）。
enum LinkKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case dependency
    case sharedEvidence
    case conflict
    case reference

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dependency: return "先决依赖"
        case .sharedEvidence: return "共用证据"
        case .conflict: return "排期冲突"
        case .reference: return "关联参考"
        }
    }

    var systemImage: String {
        switch self {
        case .dependency: return "arrow.right.circle.fill"
        case .sharedEvidence: return "doc.on.doc.fill"
        case .conflict: return "exclamationmark.triangle.fill"
        case .reference: return "link"
        }
    }

    /// 是否要求保持无环（仅先决依赖需要 DAG 校验）
    var enforcesAcyclic: Bool {
        self == .dependency
    }
}

extension LinkKind {
    var color: Color {
        switch self {
        case .dependency: return .primary
        case .sharedEvidence: return .teal
        case .conflict: return .red
        case .reference: return .indigo
        }
    }
}

/// 节点间显式连线（v2 起作为依赖与跨案关联的唯一事实源）。
struct NodeLink: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var sourceNodeID: UUID
    var targetNodeID: UUID
    var kind: LinkKind
    var note: String
    var notifyOnSourceDone: Bool

    init(
        id: UUID = UUID(),
        sourceNodeID: UUID,
        targetNodeID: UUID,
        kind: LinkKind,
        note: String = "",
        notifyOnSourceDone: Bool = false
    ) {
        self.id = id
        self.sourceNodeID = sourceNodeID
        self.targetNodeID = targetNodeID
        self.kind = kind
        self.note = note
        self.notifyOnSourceDone = notifyOnSourceDone
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceNodeID, targetNodeID, kind, note, notifyOnSourceDone
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.sourceNodeID = try container.decode(UUID.self, forKey: .sourceNodeID)
        self.targetNodeID = try container.decode(UUID.self, forKey: .targetNodeID)
        self.kind = container.decodeEnumOrDefault(LinkKind.self, forKey: .kind, default: .reference)
        self.note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.notifyOnSourceDone = try container.decodeIfPresent(Bool.self, forKey: .notifyOnSourceDone) ?? false
    }
}

/// 当上游节点标记完成且连线开启 `notifyOnSourceDone` 时生成的跨案/联动提醒。
struct TriggeredAlert: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var linkID: UUID
    var sourceNodeID: UUID
    var targetNodeID: UUID
    var message: String
    var createdAt: Date
    var isResolved: Bool

    init(
        id: UUID = UUID(),
        linkID: UUID,
        sourceNodeID: UUID,
        targetNodeID: UUID,
        message: String,
        createdAt: Date = Date(),
        isResolved: Bool = false
    ) {
        self.id = id
        self.linkID = linkID
        self.sourceNodeID = sourceNodeID
        self.targetNodeID = targetNodeID
        self.message = message
        self.createdAt = createdAt
        self.isResolved = isResolved
    }

    private enum CodingKeys: String, CodingKey {
        case id, linkID, sourceNodeID, targetNodeID, message, createdAt, isResolved
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.linkID = try container.decode(UUID.self, forKey: .linkID)
        self.sourceNodeID = try container.decode(UUID.self, forKey: .sourceNodeID)
        self.targetNodeID = try container.decode(UUID.self, forKey: .targetNodeID)
        self.message = try container.decode(String.self, forKey: .message)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.isResolved = try container.decodeIfPresent(Bool.self, forKey: .isResolved) ?? false
    }
}
