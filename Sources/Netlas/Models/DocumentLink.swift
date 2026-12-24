import Foundation

/// 从 WPS/飞书/腾讯文档等分享文本中识别出的干净链接与可选标题。
struct ExtractedShareLink: Equatable {
    let title: String?
    let urlString: String
}

/// 节点上的一条文档外链（链接式接入）：名称 + URL，点击用默认浏览器打开。
/// 面向 WPS 金山文档等云文档的分享链接——个人版无公开 API 可对接，故只存链接不存文件。
/// 与 `DocumentAttachment`（本地文件 Bookmark 引用）是两条独立通道，互不影响。
struct DocumentLink: Identifiable, Codable, Hashable, Sendable {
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

    // MARK: - 智能分享文本解析

    private static let urlPattern = #"https?://[^\s<>"'（）()【】\[\]《》]+"#

    private static let hardStopCharacters = CharacterSet(
        charactersIn: "，。；：！？、）】》」』“”‘’"
    )

    private static let trailingStopCharacters = CharacterSet(
        charactersIn: "，。；：！？、）】》」』“”‘’,.;:!?)]}"
    )

    private static let shareWrappers = [
        "【金山文档 | WPS云文档】",
        "【金山文档|WPS云文档】",
        "【金山文档】",
        "【WPS云文档】",
        "【WPS 文档】",
        "【飞书文档】",
        "【飞书云文档】",
        "【腾讯文档】",
        "【钉钉文档】",
        "【企业微信文档】",
        "【石墨文档】",
    ]

    private static let shareLeadIns = [
        "点击链接查看文档：",
        "点击链接查看：",
        "分享文档：",
        "分享文件：",
        "链接：",
    ]

    private static let shareTrailingBoilerplate = [
        "邀请你一起共同编辑",
        "邀请你共同编辑",
        "邀请你一起协作",
        "点击链接打开",
    ]

    private static let shareMetaPrefixes = [
        "密码：",
        "密码:",
        "提取码：",
        "提取码:",
        "访问码：",
        "访问码:",
    ]

    /// 解析微信/WPS/飞书等粘贴的分享文本：取第一个 http(s) 链接、剥离尾部标点，
    /// 并从链接前后文本中提取平台分享标题。无合法链接时返回 nil。
    static func extractFromSharedText(_ raw: String) -> ExtractedShareLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let source = trimmed as NSString
        guard let regex = try? NSRegularExpression(
            pattern: urlPattern,
            options: [.caseInsensitive]
        ) else { return nil }
        guard let match = regex.firstMatch(
            in: trimmed,
            options: [],
            range: NSRange(location: 0, length: source.length)
        ) else { return nil }

        let rawURL = source.substring(with: match.range)
        let beforeText = source.substring(to: match.range.location)
        let afterText = source.substring(from: match.range.location + match.range.length)
        let cleanURL = cleanedURL(rawURL)
        guard validatedURL(from: cleanURL) != nil else { return nil }

        let beforeTitle = cleanShareTitle(beforeText)
        let afterTitle = cleanShareTitle(afterText)
        return ExtractedShareLink(
            title: beforeTitle ?? afterTitle,
            urlString: cleanURL
        )
    }

    private static func cleanedURL(_ raw: String) -> String {
        var candidate = raw
        if let stop = candidate.rangeOfCharacter(from: hardStopCharacters) {
            candidate = String(candidate[..<stop.lowerBound])
        }
        candidate = candidate.trimmingCharacters(in: trailingStopCharacters)
        return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanShareTitle(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        for wrapper in shareWrappers {
            text = text.replacingOccurrences(
                of: wrapper,
                with: "",
                options: [.caseInsensitive]
            )
        }
        for leadIn in shareLeadIns {
            text = text.replacingOccurrences(
                of: leadIn,
                with: "",
                options: [.caseInsensitive]
            )
        }
        for boilerplate in shareTrailingBoilerplate {
            text = text.replacingOccurrences(
                of: boilerplate,
                with: "",
                options: [.caseInsensitive]
            )
        }

        let wrapperCharacters = CharacterSet(
            charactersIn: "「」『』《》【】\"\"''“”‘’"
        ).union(.whitespacesAndNewlines)
        let edgePunctuation = CharacterSet(charactersIn: ":：-—|·，。；！？、")
            .union(.whitespacesAndNewlines)
        text = text.trimmingCharacters(in: wrapperCharacters)
        text = text.trimmingCharacters(in: edgePunctuation)
        text = text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !text.isEmpty else { return nil }
        if shareMetaPrefixes.contains(where: { text.hasPrefix($0) }) {
            return nil
        }
        return text
    }
}
