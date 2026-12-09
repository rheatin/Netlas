import Foundation

/// 人员库中的人员（全局实体）：同一个人可被多个案件以不同诉讼地位/归属引用。
/// 诉讼地位与归属不落在 Person 上，而落在项目侧的 `PartyReference` 上——
/// 同一人在 A 案可以是原告、在 B 案是被告。
struct Person: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var kind: PersonKind
    var phone: String?
    var note: String?

    init(
        id: UUID = UUID(),
        name: String,
        kind: PersonKind = .natural,
        phone: String? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.phone = phone
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, phone, note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        // 类型缺失/未知值容错为自然人，不整档拒读。
        if let raw = (try? container.decodeIfPresent(String.self, forKey: .kind)) ?? nil,
           let parsed = PersonKind(rawValue: raw) {
            self.kind = parsed
        } else {
            self.kind = .natural
        }
        self.phone = try container.decodeIfPresent(String.self, forKey: .phone)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
    }

    /// 迁移推断：名称带机构后缀（公司/集团/银行等）按法人处理，其余按自然人。
    /// 仅用于旧数据迁移的初始值，用户可在人员库中改。
    static func inferredKind(forName name: String) -> PersonKind {
        let orgMarkers = ["公司", "集团", "银行", "事务所", "中心", "厂", "店", "院", "局", "委员会", "合作社", "基金会"]
        return orgMarkers.contains(where: { name.contains($0) }) ? .legalEntity : .natural
    }
}

/// 人员类型。
enum PersonKind: String, Codable, CaseIterable, Identifiable {
    case natural
    case legalEntity
    case otherOrganization

    var id: String { rawValue }

    var label: String {
        switch self {
        case .natural: return "自然人"
        case .legalEntity: return "法人"
        case .otherOrganization: return "其他组织"
        }
    }
}

/// 项目对人员的当事人引用：诉讼地位与归属挂在引用上（同一人在不同案件可不同）。
struct PartyReference: Codable, Equatable, Hashable {
    var personId: UUID
    var role: PartyRole?
    var side: PartySide?

    init(personId: UUID, role: PartyRole? = nil, side: PartySide? = nil) {
        self.personId = personId
        self.role = role
        self.side = side
    }

    private enum CodingKeys: String, CodingKey {
        case personId, role, side
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.personId = try container.decode(UUID.self, forKey: .personId)
        if let raw = (try? container.decodeIfPresent(String.self, forKey: .role)) ?? nil {
            self.role = PartyRole(rawValue: raw)
        } else {
            self.role = nil
        }
        if let raw = (try? container.decodeIfPresent(String.self, forKey: .side)) ?? nil {
            self.side = PartySide(rawValue: raw)
        } else {
            self.side = nil
        }
    }
}

/// 人员之间的关系类型。方向有意义：fromId 一侧是关系的主动方
/// （如代理人、法定代表人、担保人、股东），展示时按视角给反向称谓。
enum PersonRelationType: String, Codable, CaseIterable, Identifiable {
    case agency
    case legalRepresentative
    case guarantee
    case shareholder
    case kinship
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .agency: return "委托代理"
        case .legalRepresentative: return "法定代表人"
        case .guarantee: return "担保"
        case .shareholder: return "股东/控股"
        case .kinship: return "亲属"
        case .other: return "其他关联"
        }
    }

    /// 从 fromId 视角的读法：「（我）代理 → 对方」。
    var outgoingLabel: String {
        switch self {
        case .agency: return "代理"
        case .legalRepresentative: return "任法定代表人"
        case .guarantee: return "担保"
        case .shareholder: return "持股/控股"
        case .kinship: return "亲属"
        case .other: return "关联"
        }
    }

    /// 从 toId 视角的读法：「（对方是我的）代理人」。
    var incomingLabel: String {
        switch self {
        case .agency: return "代理人"
        case .legalRepresentative: return "法定代表人"
        case .guarantee: return "担保人"
        case .shareholder: return "股东"
        case .kinship: return "亲属"
        case .other: return "关联"
        }
    }
}

/// 人员关系：fromId → toId，方向有意义。
struct PersonRelation: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var fromId: UUID
    var toId: UUID
    var type: PersonRelationType
    var note: String?

    init(
        id: UUID = UUID(),
        fromId: UUID,
        toId: UUID,
        type: PersonRelationType,
        note: String? = nil
    ) {
        self.id = id
        self.fromId = fromId
        self.toId = toId
        self.type = type
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case id, fromId, toId, type, note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.fromId = try container.decode(UUID.self, forKey: .fromId)
        self.toId = try container.decode(UUID.self, forKey: .toId)
        if let raw = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? nil,
           let parsed = PersonRelationType(rawValue: raw) {
            self.type = parsed
        } else {
            self.type = .other
        }
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
    }
}
