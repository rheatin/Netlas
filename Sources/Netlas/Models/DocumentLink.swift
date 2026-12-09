import Foundation

/// 节点上的一条文档外链（链接式接入）：名称 + URL，点击用默认浏览器打开。
/// 面向 WPS 金山文档等云文档的分享链接——个人版无公开 API 可对接，故只存链接不存文件。
/// 与 `DocumentAttachment`（本地文件 Bookmark 引用）是两条独立通道，互不影响。
struct DocumentLink: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// 备注（可选）：用于在 ⌘K 中按备注定位外链。
    var note: String?
    var urlString: String
    var addedAt: Date = Date()

    init(
        id: UUID = UUID(),
        name: String,
        note: String? = nil,
        urlString: String,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.urlString = urlString
        self.addedAt = addedAt
    }

    /// 展示名：与旧字段 `name` 保持同一来源，避免两处名称漂移。
    var displayName: String {
        get { name }
        set { name = newValue }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, note, urlString, addedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
        self.urlString = try container.decodeIfPresent(String.self, forKey: .urlString) ?? ""
        self.addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }

    /// 基本合法性校验：必须是 http/https 且带主机名；非法链接不许存（调用方据此拒绝）。
    static func validatedURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    static func isValid(_ raw: String) -> Bool {
        validatedURL(from: raw) != nil
    }

    /// 校验通过的 URL（展示与打开用）；数据已过校验，理论上恒非 nil。
    var url: URL? { Self.validatedURL(from: urlString) }

    /// 展示用主机名（如 kdocs.cn），解析失败时为空串。
    var host: String { url?.host ?? "" }
}
