import Foundation
import SwiftUI

/// 项目配色：存枚举 rawValue，视图层再映射到 SwiftUI Color。
/// `.custom` 的具体色值单独存放在 `Project.customColorHex`。
enum ProjectColor: String, Codable, CaseIterable, Identifiable {
    case blue
    case purple
    case green
    case orange
    case pink
    case teal
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .green: return "绿色"
        case .orange: return "橙色"
        case .pink: return "粉色"
        case .teal: return "青色"
        case .custom: return "自定义"
        }
    }

    /// 编辑器预设行展示的固定颜色（`.custom` 一格单独渲染为色轮入口）。
    static var presets: [ProjectColor] {
        [.blue, .purple, .green, .orange, .pink, .teal]
    }
}

extension ProjectColor {
    var color: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .green: return .green
        case .orange: return .orange
        case .pink: return .pink
        case .teal: return .teal
        case .custom: return .gray // 占位回退：真实颜色走 resolvedColor(customHex:)
        }
    }

    /// 解析最终显示颜色：`.custom` 时取项目保存的十六进制色，缺失/非法时回退中性灰。
    func resolvedColor(customHex: String?) -> Color {
        guard self == .custom else { return color }
        if let hex = customHex, let rgb = RGBHex.components(from: hex) {
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return .gray
    }
}

/// `#RRGGBB` 十六进制颜色与 RGB 分量互转（纯函数，模型层与单测共用）。
enum RGBHex {
    static func components(from hex: String) -> (red: Double, green: Double, blue: Double)? {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    static func string(red: Double, green: Double, blue: Double) -> String {
        func byte(_ component: Double) -> Int {
            Int((min(max(component, 0), 1) * 255).rounded())
        }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}

/// 当事人诉讼地位（法律模板）：单选，与归属正交。
/// 第三人暂不区分有无独立请求权，保持单项，避免过度建模。
enum PartyRole: String, Codable, CaseIterable, Identifiable {
    case plaintiff
    case defendant
    case thirdParty
    case applicant
    case respondent
    case appellant
    case appellee
    case enforcementApplicant
    case enforcementDebtor

    var id: String { rawValue }

    var label: String {
        switch self {
        case .plaintiff: return "原告"
        case .defendant: return "被告"
        case .thirdParty: return "第三人"
        case .applicant: return "申请人"
        case .respondent: return "被申请人"
        case .appellant: return "上诉人"
        case .appellee: return "被上诉人"
        case .enforcementApplicant: return "申请执行人"
        case .enforcementDebtor: return "被执行人"
        }
    }
}

/// 当事人归属（办案视角的站队标记）：与诉讼地位正交——原告可能是我方，也可能是对方。
enum PartySide: String, Codable, CaseIterable, Identifiable {
    case ours
    case opposing
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ours: return "我方"
        case .opposing: return "对方"
        case .other: return "其他"
        }
    }
}

/// 项目 / 案件：一条时间轴泳道对应一个项目/案件。
struct Project: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var color: ProjectColor
    /// `color == .custom` 时的自选色（`#RRGGBB`）；旧数据无此字段，解码为 nil。
    var customColorHex: String?
    var caseNumber: String?
    var clientName: String?
    /// 当事人的诉讼地位（原告/被告/…）；旧数据无此字段，解码为 nil（未定）。
    var partyRole: PartyRole?
    /// 当事人的归属（我方/对方/其他）；旧数据无此字段，解码为 nil（未定）。
    var partySide: PartySide?
    /// 当事人引用列表（指向全局人员库 Person）。clientName/partyRole/partySide 为
    /// 旧版单当事人字段，仅作解码输入：AppData 解码时迁移为 Person + 引用并清空。
    var parties: [PartyReference]
    var court: String?
    var isArchived: Bool
    /// 绑定的本地案件卷宗文件夹路径。
    var folderPath: String?
    /// 案件卷宗文件夹的 macOS Bookmark。
    var folderBookmarkData: Data?
    /// 未来行业模板可附加的结构化扩展字段，不改变核心 schema。
    var customFields: [String: String]?

    init(
        id: UUID = UUID(),
        name: String,
        color: ProjectColor,
        customColorHex: String? = nil,
        caseNumber: String? = nil,
        clientName: String? = nil,
        partyRole: PartyRole? = nil,
        partySide: PartySide? = nil,
        parties: [PartyReference] = [],
        court: String? = nil,
        isArchived: Bool = false,
        folderPath: String? = nil,
        folderBookmarkData: Data? = nil,
        customFields: [String: String]? = nil
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.customColorHex = customColorHex
        self.caseNumber = caseNumber
        self.clientName = clientName
        self.partyRole = partyRole
        self.partySide = partySide
        self.parties = parties
        self.court = court
        self.isArchived = isArchived
        self.folderPath = folderPath
        self.folderBookmarkData = folderBookmarkData
        self.customFields = customFields
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, color, customColorHex, caseNumber, clientName, partyRole, partySide, parties, court, isArchived
        case folderPath, folderBookmarkData, customFields
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.color = container.decodeEnumOrDefault(ProjectColor.self, forKey: .color, default: .blue)
        self.customColorHex = try container.decodeIfPresent(String.self, forKey: .customColorHex)
        self.caseNumber = try container.decodeIfPresent(String.self, forKey: .caseNumber)
        self.clientName = try container.decodeIfPresent(String.self, forKey: .clientName)
        // 诉讼地位/归属：缺字段或未知 raw 值（新版本数据/手改 JSON）一律容错为 nil（未定），不整档拒读。
        if let raw = (try? container.decodeIfPresent(String.self, forKey: .partyRole)) ?? nil {
            self.partyRole = PartyRole(rawValue: raw)
        } else {
            self.partyRole = nil
        }
        if let raw = (try? container.decodeIfPresent(String.self, forKey: .partySide)) ?? nil {
            self.partySide = PartySide(rawValue: raw)
        } else {
            self.partySide = nil
        }
        self.parties = try container.decodeIfPresent([PartyReference].self, forKey: .parties) ?? []
        self.court = try container.decodeIfPresent(String.self, forKey: .court)
        self.isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        self.folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath)
        self.folderBookmarkData = try container.decodeIfPresent(Data.self, forKey: .folderBookmarkData)
        self.customFields = try container.decodeIfPresent([String: String].self, forKey: .customFields)
    }
}

extension Project {
    /// 视图层统一入口：预设色或自定义色的最终显示颜色。
    var displayColor: Color { color.resolvedColor(customHex: customColorHex) }

    /// 搜索与副标题用的当事人文本：已定诉讼地位时前缀地位标签，如「原告 华盛建工集团」；未定则仅当事人名。
    var clientDisplayText: String? {
        guard let clientName, !clientName.isEmpty else { return nil }
        if let partyRole {
            return "\(partyRole.label) \(clientName)"
        }
        return clientName
    }

    /// 首要当事人引用（列表首个）；展示与徽章以它为准。
    var primaryParty: PartyReference? { parties.first }

    /// 生效的诉讼地位：优先引用上的，其次旧字段（迁移前构造的项目）。
    var effectivePartyRole: PartyRole? { primaryParty?.role ?? partyRole }

    /// 生效的归属：优先引用上的，其次旧字段。
    var effectivePartySide: PartySide? { primaryParty?.side ?? partySide }

    /// 人员库解析后的当事人展示文本：优先首要引用（地位前缀 + 人员姓名），无引用时回退旧字段文本。
    func partyDisplayText(personNames: [UUID: String]) -> String? {
        if let primary = primaryParty, let name = personNames[primary.personId], !name.isEmpty {
            if let role = primary.role {
                return "\(role.label) \(name)"
            }
            return name
        }
        return clientDisplayText
    }
}

/// 侧栏统一案件筛选：关键词、登记单位、案件阶段与“仅待办”四维条件。
/// 右栏所有视图共享同一实例，确保左侧行集与右侧数据范围完全一致。
struct SidebarCaseFilter: Equatable, Hashable, Sendable {
    static let unassignedUnitKey = "__UNASSIGNED_UNIT__"

    var searchText: String = ""
    /// nil = 全部单位；unassignedUnitKey = 未填登记单位；其他为具体登记单位名。
    var unit: String? = nil
    /// nil = 全部阶段；否则按案件阶段关键词过滤。
    var stage: String? = nil
    /// 仅显示含至少一个未完成节点的案件。
    var onlyWithActionableNodes: Bool = false
    /// 显式勾选的案件。空集合表示不额外收窄；非空时与其余筛选条件取交集。
    var selectedProjectIDs: Set<UUID> = []

    var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isActive: Bool {
        hasFilterCriteria || !selectedProjectIDs.isEmpty
    }

    /// 关键词、单位、阶段与仅待办是否至少有一项启用。多选集合不算筛选条件。
    var hasFilterCriteria: Bool {
        !trimmedSearch.isEmpty || unit != nil || stage != nil || onlyWithActionableNodes
    }

    var summaryParts: [String] {
        var parts: [String] = []
        if !selectedProjectIDs.isEmpty {
            parts.append("已选 \(selectedProjectIDs.count) 案")
        }
        if let unit {
            parts.append(unit == Self.unassignedUnitKey ? "未填单位" : unit)
        }
        if let stage {
            parts.append(stage)
        }
        if onlyWithActionableNodes {
            parts.append("仅待办")
        }
        if !trimmedSearch.isEmpty {
            parts.append("「\(trimmedSearch)」")
        }
        return parts
    }

    var summaryText: String {
        summaryParts.joined(separator: " · ")
    }
}
