import Foundation

/// 人员库中的人员（全局实体）：同一个人可被多个案件以不同诉讼地位/归属引用。
/// 诉讼地位与归属不落在 Person 上，而落在项目侧的 `PartyReference` 上——
/// 同一人在 A 案可以是原告、在 B 案是被告。
struct Person: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var name: String
    var kind: PersonKind
    var phone: String?
    var note: String?
    /// 所属律所（主要供律师类型使用）；v3 及更旧数据无此字段，解码为 nil。
    var lawFirm: String?
    /// 曾用名 / 简称 / 别名列表（用于检索与快速定位）；v3 及更旧数据无此字段，解码为空数组。
    var aliases: [String]

    init(
        id: UUID = UUID(),
        name: String,
        kind: PersonKind = .natural,
        phone: String? = nil,
        note: String? = nil,
        lawFirm: String? = nil,
        aliases: [String] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.phone = phone
        self.note = note
        self.lawFirm = lawFirm
        self.aliases = aliases
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, phone, note, lawFirm, aliases
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        // 类型缺失/未知值容错为自然人，不整档拒读。
        self.kind = container.decodeEnumOrDefault(PersonKind.self, forKey: .kind, default: .natural)
        self.phone = try container.decodeIfPresent(String.self, forKey: .phone)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
        self.lawFirm = try container.decodeIfPresent(String.self, forKey: .lawFirm)
        self.aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
    }

    /// 跨姓名、律所、电话、备注与别名的不区分大小写检索匹配。
    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if name.localizedCaseInsensitiveContains(trimmed) { return true }
        if let lawFirm, lawFirm.localizedCaseInsensitiveContains(trimmed) { return true }
        if let phone, phone.localizedCaseInsensitiveContains(trimmed) { return true }
        if let note, note.localizedCaseInsensitiveContains(trimmed) { return true }
        if aliases.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) }) { return true }
        return false
    }

    /// 迁移推断：名称带机构后缀（公司/集团/银行等）按法人处理，其余按自然人。
    /// 仅用于旧数据迁移的初始值，用户可在人员库中改。
    static func inferredKind(forName name: String) -> PersonKind {
        let orgMarkers = ["公司", "集团", "银行", "事务所", "中心", "厂", "店", "院", "局", "委员会", "合作社", "基金会"]
        return orgMarkers.contains(where: { name.contains($0) }) ? .legalEntity : .natural
    }
}

/// 人员类型。
enum PersonKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case natural
    case legalEntity
    case otherOrganization
    case lawyer
    case internalContact

    var id: String { rawValue }

    var label: String {
        switch self {
        case .natural: return "自然人"
        case .legalEntity: return "法人"
        case .otherOrganization: return "其他组织"
        case .lawyer: return "律师"
        case .internalContact: return "内部联系人"
        }
    }

    /// 统一主体类型图标（人员库、关系图谱、快速定位单一事实源）。
    var systemImage: String {
        switch self {
        case .natural: return "person.fill"
        case .legalEntity: return "building.2.fill"
        case .otherOrganization: return "building.columns.fill"
        case .lawyer: return "briefcase.fill"
        case .internalContact: return "person.crop.circle.badge.checkmark"
        }
    }

    /// 自然人 / 律师 / 内部联系人属于个人实体，法人 / 其他组织属于机构实体。
    var isIndividual: Bool {
        switch self {
        case .natural, .lawyer, .internalContact: return true
        case .legalEntity, .otherOrganization: return false
        }
    }
}

/// 项目对人员的当事人引用：诉讼地位与归属挂在引用上（同一人在不同案件可不同）。
struct PartyReference: Codable, Equatable, Hashable, Sendable {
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
        self.role = container.decodeOptionalEnum(PartyRole.self, forKey: .role)
        self.side = container.decodeOptionalEnum(PartySide.self, forKey: .side)
    }
}

/// 人员之间的关系类型。方向有意义：fromId 一侧是关系的主动方
/// （如代理人、法定代表人、担保人、股东），展示时按视角给反向称谓。
enum PersonRelationType: String, Codable, CaseIterable, Identifiable, Sendable {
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
struct PersonRelation: Identifiable, Codable, Equatable, Hashable, Sendable {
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
        self.type = container.decodeEnumOrDefault(PersonRelationType.self, forKey: .type, default: .other)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
    }
}
