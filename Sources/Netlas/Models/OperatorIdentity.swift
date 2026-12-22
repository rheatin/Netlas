import Foundation

/// 当前工作区操作人身份配置（本地多身份切换与审计署名用）。
struct OperatorIdentity: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var displayName: String
    var roleTitle: String?
    var avatarColorHex: String
    var createdAt: Date

    static let presetColorHexes: [String] = [
        "#3B6EA5",
        "#2E7D6B",
        "#B85D3B",
        "#7A5EA7",
        "#8C651E",
        "#4A6B82",
        "#9E4758",
        "#557A46",
    ]

    static let presetRoleSuggestions: [String] = roleSuggestions(for: .legal)

    static func roleSuggestions(for template: WorkspaceTemplate) -> [String] {
        switch template {
        case .legal:
            return ["主办律师", "协办律师", "合伙人", "律师助理", "风控法务", "项目负责人"]
        case .engineering:
            return ["项目负责人", "技术负责人", "产品经理", "研发工程师", "QA 测试", "架构师"]
        case .consulting:
            return ["项目总监", "主责顾问", "高级顾问", "分析师", "合伙人", "交付经理"]
        case .general:
            return ["项目负责人", "主责成员", "协作成员", "审核人", "外部顾问", "团队主管"]
        }
    }

    private static let cjkSuffixes: [String] = [
        "律师",
        "老师",
        "主任",
        "助理",
        "法务",
        "经理",
        "顾问",
        "总监",
    ]

    private static let rejectedDeviceOrGenericExact: Set<String> = [
        "localhost",
        "admin",
        "administrator",
        "root",
        "user",
        "guest",
        "mac",
    ]

    private static let rejectedDeviceMarkers: [String] = [
        "macbook",
        "imac",
        "mac mini",
        "mac studio",
        "mac pro",
    ]

    init(
        id: UUID = UUID(),
        displayName: String,
        roleTitle: String? = nil,
        avatarColorHex: String = OperatorIdentity.presetColorHexes[0],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.roleTitle = roleTitle
        self.avatarColorHex = avatarColorHex
        self.createdAt = createdAt
    }

    var initials: String {
        Self.makeInitials(from: displayName)
    }

    var displayLabel: String {
        if let role = roleTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty {
            return "\(displayName)（\(role)）"
        }
        return displayName
    }

    private static func isHanScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF,
             0x3400...0x4DBF,
             0x20000...0x2A6DF,
             0x2A700...0x2B73F,
             0x2B740...0x2B81F,
             0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }

    /// 从显示名提取头像缩写：中文仅提取汉字、去常见职业称谓与「小/老」前缀后取首字，英文剥离标点后取首字母（最多 2 位）。
    static func makeInitials(from raw: String, emptyFallback: String = "用") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return emptyFallback }

        let hanScalars = trimmed.unicodeScalars.filter(isHanScalar)
        if !hanScalars.isEmpty {
            var working = String(String.UnicodeScalarView(hanScalars))
            for suffix in cjkSuffixes where working.hasSuffix(suffix) {
                let candidate = String(working.dropLast(suffix.count))
                if !candidate.isEmpty {
                    working = candidate
                    break
                }
            }
            if working.count >= 2, let first = working.first, first == "小" || first == "老" {
                working.removeFirst()
            }
            if let first = working.first {
                return String(first)
            }
            return emptyFallback
        }

        let tokens = trimmed
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        if tokens.count >= 2 {
            let pair = tokens.prefix(2).compactMap { $0.first }.map { String($0).uppercased() }.joined()
            return pair.isEmpty ? emptyFallback : pair
        }
        if let token = tokens.first, let firstChar = token.first {
            return String(firstChar).uppercased()
        }
        return emptyFallback
    }

    /// 清洗系统用户全名，过滤常见设备名与通用占位账号名；不合格时回退为指定默认名（默认「办案人员」）。
    static func sanitizeSystemFullName(_ raw: String, fallbackName: String = "办案人员") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallbackName }
        let lower = trimmed.lowercased()
        if rejectedDeviceOrGenericExact.contains(lower) {
            return fallbackName
        }
        if rejectedDeviceMarkers.contains(where: { lower.contains($0) }) {
            return fallbackName
        }
        if lower.hasSuffix("的mac") || lower.hasSuffix("'s mac") || lower.hasSuffix("’s mac") {
            return fallbackName
        }
        let words = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        if words.contains("mac") {
            return fallbackName
        }
        return String(trimmed.prefix(32))
    }
}

/// 写入审计日志的操作人快照（纯标量与可选字符串，无 Date/Dictionary，保证哈希序列化完全确定性）。
struct AuditActorSnapshot: Codable, Equatable, Hashable, Sendable {
    var actorID: UUID
    var displayName: String
    var roleTitle: String?
    var avatarColorHex: String
    var isSystem: Bool

    init(
        actorID: UUID,
        displayName: String,
        roleTitle: String? = nil,
        avatarColorHex: String = "#3B6EA5",
        isSystem: Bool = false
    ) {
        self.actorID = actorID
        self.displayName = displayName
        self.roleTitle = roleTitle
        self.avatarColorHex = avatarColorHex
        self.isSystem = isSystem
    }

    init(from identity: OperatorIdentity) {
        self.actorID = identity.id
        self.displayName = identity.displayName
        self.roleTitle = identity.roleTitle
        self.avatarColorHex = identity.avatarColorHex
        self.isSystem = false
    }

    static let system = AuditActorSnapshot(
        actorID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        displayName: "系统自动",
        roleTitle: nil,
        avatarColorHex: "#6B7280",
        isSystem: true
    )

    var initials: String {
        isSystem ? "系" : OperatorIdentity.makeInitials(from: displayName)
    }

    var displayLabel: String {
        if let role = roleTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty {
            return "\(displayName)（\(role)）"
        }
        return displayName
    }
}

/// 写入审计日志的 AI 代理角色快照（纯标量/字符串/UUID，无 Date/Double/Dictionary，保证哈希链序列化完全确定性）。
struct AuditDelegatedActorSnapshot: Codable, Equatable, Hashable, Sendable {
    var profileID: UUID
    var displayName: String
    var roleTitle: String
    var avatarColorHex: String
    var providerKind: String
    var modelIdentifier: String
    var sourceCount: Int

    init(
        profileID: UUID,
        displayName: String,
        roleTitle: String,
        avatarColorHex: String = "#7A5EA7",
        providerKind: String,
        modelIdentifier: String,
        sourceCount: Int = 1
    ) {
        self.profileID = profileID
        self.displayName = displayName
        self.roleTitle = roleTitle
        self.avatarColorHex = avatarColorHex
        self.providerKind = providerKind
        self.modelIdentifier = modelIdentifier
        self.sourceCount = max(0, sourceCount)
    }

    var initials: String {
        OperatorIdentity.makeInitials(from: displayName, emptyFallback: "AI")
    }

    var displayBadgeText: String {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty && !trimmedModel.isEmpty {
            return "\(trimmedName) · \(trimmedModel)"
        }
        if !trimmedName.isEmpty {
            return trimmedName
        }
        let trimmedRole = roleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedRole.isEmpty ? "AI 助理" : trimmedRole
    }
}
