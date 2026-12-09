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

/// 项目 / 案件：一条时间轴泳道对应一个项目/案件。
struct Project: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var color: ProjectColor
    /// `color == .custom` 时的自选色（`#RRGGBB`）；旧数据无此字段，解码为 nil。
    var customColorHex: String?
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
        customColorHex: String? = nil,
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
        self.customColorHex = customColorHex
        self.caseNumber = caseNumber
        self.clientName = clientName
        self.court = court
        self.isArchived = isArchived
        self.folderPath = folderPath
        self.folderBookmarkData = folderBookmarkData
        self.customFields = customFields
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, color, customColorHex, caseNumber, clientName, court, isArchived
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
}
