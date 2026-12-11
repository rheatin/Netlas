import Foundation

/// 用户命名的聚焦案件组。保存项目 id 顺序，应用时恢复为同一批案件。
struct SavedCaseGroup: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var projectIDs: [UUID]
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        projectIDs: [UUID],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.projectIDs = projectIDs
        self.createdAt = createdAt
    }
}
