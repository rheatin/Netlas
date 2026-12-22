import Foundation
import SwiftUI

/// 卷宗文档分类。纯值类型，仅提供展示用图标与颜色。
enum DocumentCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case evidence
    case pleading
    case courtOrder
    case correspondence
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .evidence: return "证据材料"
        case .pleading: return "法律文书"
        case .courtOrder: return "法院裁定"
        case .correspondence: return "往来函件"
        case .other: return "其他参考"
        }
    }

    var systemImage: String {
        switch self {
        case .evidence: return "doc.text.magnifyingglass"
        case .pleading: return "doc.richtext"
        case .courtOrder: return "building.columns"
        case .correspondence: return "envelope.open"
        case .other: return "paperclip"
        }
    }

    var color: Color {
        switch self {
        case .evidence: return .orange
        case .pleading: return .blue
        case .courtOrder: return .purple
        case .correspondence: return .teal
        case .other: return .secondary
        }
    }
}

/// 节点上的一条文档引用。默认以 macOS Bookmark 原地引用用户文件，绝不复制或锁定原件。
struct DocumentAttachment: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var displayName: String
    var originalFileName: String
    var lastKnownPath: String
    var bookmarkData: Data?
    var isDirectory: Bool = false
    var category: DocumentCategory = .other
    var note: String? = nil
    var addedAt: Date = Date()

    init(
        id: UUID = UUID(),
        displayName: String,
        originalFileName: String,
        lastKnownPath: String,
        bookmarkData: Data? = nil,
        isDirectory: Bool = false,
        category: DocumentCategory = .other,
        note: String? = nil,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.originalFileName = originalFileName
        self.lastKnownPath = lastKnownPath
        self.bookmarkData = bookmarkData
        self.isDirectory = isDirectory
        self.category = category
        self.note = note
        self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, originalFileName, lastKnownPath, bookmarkData
        case isDirectory, category, note, addedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.lastKnownPath = try container.decodeIfPresent(String.self, forKey: .lastKnownPath) ?? ""
        let fallbackName = URL(fileURLWithPath: lastKnownPath).lastPathComponent
        self.originalFileName = try container.decodeIfPresent(String.self, forKey: .originalFileName)
            ?? fallbackName
        self.displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
            ?? originalFileName
        self.bookmarkData = try container.decodeIfPresent(Data.self, forKey: .bookmarkData)
        self.isDirectory = try container.decodeIfPresent(Bool.self, forKey: .isDirectory) ?? false
        self.category = container.decodeEnumOrDefault(
            DocumentCategory.self,
            forKey: .category,
            default: .other
        )
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
        self.addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }
}

/// 文档解析结果：可用 / 书签过期但可刷新 / 已失联。
enum ResolvedDocumentState {
    case available(URL)
    case stale(URL, refreshedBookmark: Data?)
    case missing(lastKnownPath: String)
}
