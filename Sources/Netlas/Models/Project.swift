import Foundation
import SwiftUI

/// 项目配色：存枚举 rawValue，视图层再映射到 SwiftUI Color。
enum ProjectColor: String, Codable, CaseIterable, Identifiable {
    case blue
    case purple
    case green
    case orange
    case pink
    case teal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .green: return "绿色"
        case .orange: return "橙色"
        case .pink: return "粉色"
        case .teal: return "青色"
        }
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
        }
    }
}

/// 项目 / 案件：一条时间轴泳道对应一个项目/案件。
struct Project: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var color: ProjectColor
    var caseNumber: String?
    var clientName: String?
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
        caseNumber: String? = nil,
        clientName: String? = nil,
        court: String? = nil,
        isArchived: Bool = false,
        folderPath: String? = nil,
        folderBookmarkData: Data? = nil,
        customFields: [String: String]? = nil
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.caseNumber = caseNumber
        self.clientName = clientName
        self.court = court
        self.isArchived = isArchived
        self.folderPath = folderPath
        self.folderBookmarkData = folderBookmarkData
        self.customFields = customFields
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, color, caseNumber, clientName, court, isArchived
        case folderPath, folderBookmarkData, customFields
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.color = container.decodeEnumOrDefault(ProjectColor.self, forKey: .color, default: .blue)
        self.caseNumber = try container.decodeIfPresent(String.self, forKey: .caseNumber)
        self.clientName = try container.decodeIfPresent(String.self, forKey: .clientName)
        self.court = try container.decodeIfPresent(String.self, forKey: .court)
        self.isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        self.folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath)
        self.folderBookmarkData = try container.decodeIfPresent(Data.self, forKey: .folderBookmarkData)
        self.customFields = try container.decodeIfPresent([String: String].self, forKey: .customFields)
    }
}
