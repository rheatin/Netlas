import Foundation
import CryptoKit

// MARK: - Provider & Endpoint Detection

/// AI 服务端协议家族。
enum AIProviderProtocol: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case openAICompatible
    case anthropicMessages
    case ollamaNative

    var id: String { rawValue }

    var label: String {
        switch self {
        case .openAICompatible: return "OpenAI 兼容接口"
        case .anthropicMessages: return "Anthropic Messages"
        case .ollamaNative: return "Ollama 原生接口"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAICompatible: return "https://api.openai.com/v1"
        case .anthropicMessages: return "https://api.anthropic.com"
        case .ollamaNative: return "http://127.0.0.1:11434"
        }
    }

    var supportsZeroDataLeaveByDefault: Bool {
        self == .ollamaNative
    }
}

/// AI 数据隐私边界模式。
enum AIPrivacyMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case localOffline
    case cloudRedactedPII
    case cloudRawTextOnly
    case cloudFullMultimodal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .localOffline: return "纯本地离线（不出本机）"
        case .cloudRedactedPII: return "云端脱敏文本（默认推荐）"
        case .cloudRawTextOnly: return "云端纯文本（含原文字段）"
        case .cloudFullMultimodal: return "云端完整多模态（含原图）"
        }
    }

    var shortBadge: String {
        switch self {
        case .localOffline: return "本地离线"
        case .cloudRedactedPII: return "云端脱敏"
        case .cloudRawTextOnly: return "云端原文"
        case .cloudFullMultimodal: return "云端多模态"
        }
    }

    /// 是否允许向该端点传输图像像素（本地离线模型允许传图不出本机，云端仅完整多模态允许传图）。
    var allowsImageUpload: Bool {
        switch self {
        case .localOffline, .cloudFullMultimodal:
            return true
        case .cloudRedactedPII, .cloudRawTextOnly:
            return false
        }
    }

    /// 发送文本前是否必须经过本地 PII 脱敏占位符替换。
    var requiresPIIRedaction: Bool {
        self == .cloudRedactedPII
    }
}

/// 推理思考预算（控制支持思考模式的模型延迟与消耗）。
enum AIReasoningBudget: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case none
    case low
    case medium

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "关闭深度思考（极速）"
        case .low: return "轻量推理"
        case .medium: return "标准推理"
        }
    }
}

/// AI 抽取与匹配置信度等级（支持有序比较：low < medium < high）。
enum AIConfidenceLevel: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Comparable, Sendable {
    case low
    case medium
    case high

    var id: String { rawValue }

    private var sortRank: Int {
        switch self {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        }
    }

    static func < (lhs: AIConfidenceLevel, rhs: AIConfidenceLevel) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    var label: String {
        switch self {
        case .low: return "低置信度"
        case .medium: return "中置信度"
        case .high: return "高置信度"
        }
    }
}

/// 单个 AI 模型服务端点配置（API Key 单独存放于 Keychain，不写入 JSON）。
struct AIProviderEndpointConfig: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var name: String
    var baseURL: String
    var protocolKind: AIProviderProtocol
    var isProtocolAutoDetected: Bool
    var selectedModel: String
    var discoveredModels: [String]
    var supportsVision: Bool
    var supportsStructuredOutputs: Bool
    var privacyMode: AIPrivacyMode
    var reasoningBudget: AIReasoningBudget
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        protocolKind: AIProviderProtocol = .openAICompatible,
        isProtocolAutoDetected: Bool = true,
        selectedModel: String = "",
        discoveredModels: [String] = [],
        supportsVision: Bool = false,
        supportsStructuredOutputs: Bool = false,
        privacyMode: AIPrivacyMode = .cloudRedactedPII,
        reasoningBudget: AIReasoningBudget = .none,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.baseURL = Self.normalizeBaseURL(baseURL, for: protocolKind)
        self.protocolKind = protocolKind
        self.isProtocolAutoDetected = isProtocolAutoDetected
        self.selectedModel = selectedModel
        self.discoveredModels = discoveredModels
        self.supportsVision = supportsVision
        self.supportsStructuredOutputs = supportsStructuredOutputs
        self.privacyMode = privacyMode
        self.reasoningBudget = reasoningBudget
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, baseURL, protocolKind, isProtocolAutoDetected
        case selectedModel, discoveredModels, supportsVision, supportsStructuredOutputs
        case privacyMode, reasoningBudget, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? "自定义 AI 端点"
        self.baseURL = (try? container.decodeIfPresent(String.self, forKey: .baseURL)) ?? ""
        self.protocolKind = container.decodeEnumOrDefault(
            AIProviderProtocol.self,
            forKey: .protocolKind,
            default: .openAICompatible
        )
        self.isProtocolAutoDetected = (try? container.decodeIfPresent(Bool.self, forKey: .isProtocolAutoDetected)) ?? true
        self.selectedModel = (try? container.decodeIfPresent(String.self, forKey: .selectedModel)) ?? ""
        self.discoveredModels = (try? container.decodeIfPresent([String].self, forKey: .discoveredModels)) ?? []
        self.supportsVision = (try? container.decodeIfPresent(Bool.self, forKey: .supportsVision)) ?? false
        self.supportsStructuredOutputs = (try? container.decodeIfPresent(Bool.self, forKey: .supportsStructuredOutputs)) ?? false
        self.privacyMode = container.decodeEnumOrDefault(
            AIPrivacyMode.self,
            forKey: .privacyMode,
            default: .cloudRedactedPII
        )
        self.reasoningBudget = container.decodeEnumOrDefault(
            AIReasoningBudget.self,
            forKey: .reasoningBudget,
            default: .none
        )
        self.createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    var isLoopbackHost: Bool {
        Self.isLoopbackHost(baseURL)
    }

    static func isLoopbackHost(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let candidate = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let components = URLComponents(string: candidate),
              let rawHost = components.host?.lowercased(), !rawHost.isEmpty else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost"
            || host == "127.0.0.1"
            || host == "::1"
            || host == "0.0.0.0"
            || host.hasPrefix("127.")
            || host.hasSuffix(".local") {
            return true
        }
        return false
    }

    /// 规范化用户粘贴的端点地址：去首尾空白与尾部斜杠，并剥离接口动作后缀。
    /// - OpenAI 兼容：剥离 `/chat/completions`、`/responses`、`/models`、`/completions`（保留 `/v1`）。
    /// - Anthropic Messages：剥离 `/v1/messages`、`/messages`（协议明确为 Anthropic 时一并剥离尾部 `/v1`），统一到主机/代理根路径。
    /// - Ollama 原生：剥离 `/api/tags`、`/api/chat`、`/api/generate`、`/api/show`、`/api/embed`、`/api/embeddings`、`/api`（及 Ollama 场景下的 `/v1`），统一到主机根路径。
    static func normalizeBaseURL(_ raw: String, for protocolKind: AIProviderProtocol? = nil) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        if !text.contains("://") {
            let prefix = isLoopbackHost(text) ? "http://" : "https://"
            text = prefix + text
        }

        // 丢弃意外粘贴进来的查询串或锚点
        if let qIdx = text.firstIndex(of: "?") {
            text = String(text[..<qIdx])
        }
        if let hashIdx = text.firstIndex(of: "#") {
            text = String(text[..<hashIdx])
        }

        while text.hasSuffix("/") {
            text.removeLast()
        }

        func stripSuffixIfMatched(_ source: String, suffix: String) -> String? {
            guard source.lowercased().hasSuffix(suffix) else { return nil }
            let endIdx = source.index(source.endIndex, offsetBy: -suffix.count)
            return String(source[..<endIdx])
        }

        // 先按具体协议或通用已知动作后缀剥离（长后缀优先）
        let openAISuffixes = [
            "/chat/completions",
            "/responses",
            "/completions",
            "/models",
        ]
        let anthropicSuffixes = [
            "/v1/messages",
            "/messages",
        ]
        let ollamaSuffixes = [
            "/api/embeddings",
            "/api/generate",
            "/api/embed",
            "/api/tags",
            "/api/chat",
            "/api/show",
            "/api",
        ]

        var changed = true
        while changed {
            changed = false
            while text.hasSuffix("/") {
                text.removeLast()
            }

            let suffixesToTry: [String]
            switch protocolKind {
            case .openAICompatible:
                suffixesToTry = openAISuffixes
            case .anthropicMessages:
                suffixesToTry = anthropicSuffixes + ["/v1/models", "/v1"]
            case .ollamaNative:
                suffixesToTry = ollamaSuffixes + openAISuffixes + ["/v1"]
            case .none:
                suffixesToTry = anthropicSuffixes + ollamaSuffixes + openAISuffixes
            }

            for suffix in suffixesToTry {
                if let stripped = stripSuffixIfMatched(text, suffix: suffix) {
                    // 防止剥离成仅剩 scheme ("https://")
                    if let schemeRange = stripped.range(of: "://"),
                       !stripped[schemeRange.upperBound...].isEmpty {
                        text = stripped
                        changed = true
                        break
                    }
                }
            }
        }

        while text.hasSuffix("/") {
            text.removeLast()
        }
        return text
    }
}

/// 纯函数端点协议与隐私模式启发式识别器。
enum AIEndpointDetector {
    struct DetectionResult: Equatable, Hashable, Sendable {
        var protocolKind: AIProviderProtocol
        var normalizedBaseURL: String
        var vendorLabel: String
        var suggestedPrivacyMode: AIPrivacyMode
        var probeOrder: [AIProviderProtocol]
        var confidence: AIConfidenceLevel
    }

    private static let knownOpenAIVendors: [(hostMarker: String, label: String)] = [
        ("openai.com", "OpenAI"),
        ("deepseek.com", "DeepSeek"),
        ("openrouter.ai", "OpenRouter"),
        ("dashscope.aliyuncs.com", "阿里云百炼 (DashScope)"),
        ("volces.com", "火山方舟 (豆包)"),
        ("moonshot.cn", "月之暗面 (Kimi)"),
        ("siliconflow.cn", "硅基流动 (SiliconFlow)"),
        ("googleapis.com", "Google Gemini"),
    ]

    static func detect(from rawURL: String, apiKeyHint: String? = nil) -> DetectionResult {
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKeyHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lowerKey = trimmedKey.lowercased()

        let urlForParsing: String
        if trimmedURL.isEmpty {
            urlForParsing = ""
        } else if trimmedURL.contains("://") {
            urlForParsing = trimmedURL
        } else {
            let scheme = AIProviderEndpointConfig.isLoopbackHost(trimmedURL) ? "http://" : "https://"
            urlForParsing = scheme + trimmedURL
        }

        let components = urlForParsing.isEmpty ? nil : URLComponents(string: urlForParsing)
        let rawHost = (components?.host ?? "").lowercased()
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let port = components?.port
        let rawPath = (components?.path ?? "").lowercased()
        let cleanPath = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath

        // 1. Anthropic Messages
        let isAnthropicHost = host == "anthropic.com" || host.hasSuffix(".anthropic.com") || host.contains("anthropic.com")
        let isAnthropicPath = cleanPath.contains("/v1/messages") || cleanPath.hasSuffix("/messages")
        let isAnthropicKey = lowerKey.hasPrefix("sk-ant-")
        if isAnthropicHost || isAnthropicPath || isAnthropicKey {
            let normalized = trimmedURL.isEmpty
                ? AIProviderProtocol.anthropicMessages.defaultBaseURL
                : AIProviderEndpointConfig.normalizeBaseURL(trimmedURL, for: .anthropicMessages)
            return DetectionResult(
                protocolKind: .anthropicMessages,
                normalizedBaseURL: normalized,
                vendorLabel: "Anthropic Claude",
                suggestedPrivacyMode: .cloudRedactedPII,
                probeOrder: [.anthropicMessages, .openAICompatible, .ollamaNative],
                confidence: .high
            )
        }

        // 2. Ollama Native
        let isOllamaPort = (port == 11434)
        let isOllamaPath = cleanPath.contains("/api/tags")
            || cleanPath.contains("/api/chat")
            || cleanPath.contains("/api/generate")
        let isOllamaHost = host.contains("ollama")
        if isOllamaPort || isOllamaPath || isOllamaHost {
            let normalized = AIProviderEndpointConfig.normalizeBaseURL(trimmedURL, for: .ollamaNative)
            return DetectionResult(
                protocolKind: .ollamaNative,
                normalizedBaseURL: normalized,
                vendorLabel: "Ollama 本地模型",
                suggestedPrivacyMode: .localOffline,
                probeOrder: [.ollamaNative, .openAICompatible, .anthropicMessages],
                confidence: .high
            )
        }

        // 3. Loopback local servers (:1234 LM Studio, :8080 LocalAI/llama.cpp, :8000 vLLM, etc.)
        if !trimmedURL.isEmpty && AIProviderEndpointConfig.isLoopbackHost(trimmedURL) {
            let normalized = AIProviderEndpointConfig.normalizeBaseURL(trimmedURL, for: .openAICompatible)
            let knownLocalPorts: Set<Int> = [1234, 8080, 8000]
            let confidence: AIConfidenceLevel = (port.map { knownLocalPorts.contains($0) } == true || cleanPath.contains("/v1"))
                ? .high
                : .medium
            return DetectionResult(
                protocolKind: .openAICompatible,
                normalizedBaseURL: normalized,
                vendorLabel: "本地 OpenAI 兼容服务",
                suggestedPrivacyMode: .localOffline,
                probeOrder: [.ollamaNative, .openAICompatible, .anthropicMessages],
                confidence: confidence
            )
        }

        // 4. Known OpenAI-compatible cloud hosts
        for vendor in knownOpenAIVendors {
            if host == vendor.hostMarker || host.hasSuffix(".\(vendor.hostMarker)") {
                let normalized = AIProviderEndpointConfig.normalizeBaseURL(trimmedURL, for: .openAICompatible)
                return DetectionResult(
                    protocolKind: .openAICompatible,
                    normalizedBaseURL: normalized,
                    vendorLabel: vendor.label,
                    suggestedPrivacyMode: .cloudRedactedPII,
                    probeOrder: [.openAICompatible, .anthropicMessages, .ollamaNative],
                    confidence: .high
                )
            }
        }

        // 5. Unknown custom proxy or empty URL
        let normalized = AIProviderEndpointConfig.normalizeBaseURL(trimmedURL, for: .openAICompatible)
        return DetectionResult(
            protocolKind: .openAICompatible,
            normalizedBaseURL: normalized,
            vendorLabel: "自定义 AI 端点",
            suggestedPrivacyMode: .cloudRedactedPII,
            probeOrder: [.openAICompatible, .anthropicMessages, .ollamaNative],
            confidence: trimmedURL.isEmpty ? .low : .medium
        )
    }
}

// MARK: - Role-Scoped AI Profiles

/// 内置法律办案 AI 角色类型。
enum AIRoleBuiltInKind: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case caseIntake
    case deadlineGuard
    case voucherFinance
    case chatTriage

    var id: String { rawValue }

    var label: String {
        switch self {
        case .caseIntake: return "案卷录入助手"
        case .deadlineGuard: return "期限风控助理"
        case .voucherFinance: return "票据财务助理"
        case .chatTriage: return "沟通纪要助理"
        }
    }

    var fixedProfileID: UUID {
        switch self {
        case .caseIntake:
            return UUID(uuidString: "F1000000-0000-4000-8000-000000000001")!
        case .deadlineGuard:
            return UUID(uuidString: "F1000000-0000-4000-8000-000000000002")!
        case .voucherFinance:
            return UUID(uuidString: "F1000000-0000-4000-8000-000000000003")!
        case .chatTriage:
            return UUID(uuidString: "F1000000-0000-4000-8000-000000000004")!
        }
    }
}

/// 具备独立系统指令、实体权限范围与审计署名的 AI 角色档案。
struct AIRoleProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var name: String
    var roleTitle: String
    var avatarColorHex: String
    var systemImage: String
    var builtInKind: AIRoleBuiltInKind?
    var systemPrompt: String
    var allowedEntityTypes: Set<AuditEntityType>
    var preferredEndpointID: UUID?
    var preferredModelOverride: String?
    var defaultReasoningBudget: AIReasoningBudget
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        name: String,
        roleTitle: String,
        avatarColorHex: String = "#3B6EA5",
        systemImage: String = "sparkles",
        builtInKind: AIRoleBuiltInKind? = nil,
        systemPrompt: String,
        allowedEntityTypes: Set<AuditEntityType> = [.project, .node, .person],
        preferredEndpointID: UUID? = nil,
        preferredModelOverride: String? = nil,
        defaultReasoningBudget: AIReasoningBudget = .low,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.roleTitle = roleTitle
        self.avatarColorHex = avatarColorHex
        self.systemImage = systemImage
        self.builtInKind = builtInKind
        self.systemPrompt = systemPrompt
        self.allowedEntityTypes = allowedEntityTypes
        self.preferredEndpointID = preferredEndpointID
        self.preferredModelOverride = preferredModelOverride
        self.defaultReasoningBudget = defaultReasoningBudget
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, roleTitle, avatarColorHex, systemImage, builtInKind
        case systemPrompt, allowedEntityTypes, preferredEndpointID, preferredModelOverride
        case defaultReasoningBudget, isEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? "AI 助理"
        self.roleTitle = (try? container.decodeIfPresent(String.self, forKey: .roleTitle)) ?? "智能识别助理"
        self.avatarColorHex = (try? container.decodeIfPresent(String.self, forKey: .avatarColorHex)) ?? "#3B6EA5"
        self.systemImage = (try? container.decodeIfPresent(String.self, forKey: .systemImage)) ?? "sparkles"
        self.builtInKind = container.decodeOptionalEnum(AIRoleBuiltInKind.self, forKey: .builtInKind)
        self.systemPrompt = (try? container.decodeIfPresent(String.self, forKey: .systemPrompt)) ?? ""
        if let rawTypes = try? container.decodeIfPresent([String].self, forKey: .allowedEntityTypes) {
            self.allowedEntityTypes = Set(rawTypes.compactMap { AuditEntityType(rawValue: $0) })
        } else {
            self.allowedEntityTypes = [.project, .node, .person]
        }
        self.preferredEndpointID = try? container.decodeIfPresent(UUID.self, forKey: .preferredEndpointID)
        self.preferredModelOverride = try? container.decodeIfPresent(String.self, forKey: .preferredModelOverride)
        self.defaultReasoningBudget = container.decodeEnumOrDefault(
            AIReasoningBudget.self,
            forKey: .defaultReasoningBudget,
            default: .low
        )
        self.isEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(roleTitle, forKey: .roleTitle)
        try container.encode(avatarColorHex, forKey: .avatarColorHex)
        try container.encode(systemImage, forKey: .systemImage)
        try container.encodeIfPresent(builtInKind, forKey: .builtInKind)
        try container.encode(systemPrompt, forKey: .systemPrompt)
        let sortedRawTypes = allowedEntityTypes.map(\.rawValue).sorted()
        try container.encode(sortedRawTypes, forKey: .allowedEntityTypes)
        try container.encodeIfPresent(preferredEndpointID, forKey: .preferredEndpointID)
        try container.encodeIfPresent(preferredModelOverride, forKey: .preferredModelOverride)
        try container.encode(defaultReasoningBudget, forKey: .defaultReasoningBudget)
        try container.encode(isEnabled, forKey: .isEnabled)
    }

    /// 4 个开箱即用的中国法律与财务办案角色预设（固定 UUID）。
    static let builtInPresets: [AIRoleProfile] = [
        AIRoleProfile(
            id: AIRoleBuiltInKind.caseIntake.fixedProfileID,
            name: AIRoleBuiltInKind.caseIntake.label,
            roleTitle: "立案与主体建档",
            avatarColorHex: "#3B6EA5",
            systemImage: "doc.text.magnifyingglass",
            builtInKind: .caseIntake,
            systemPrompt: """
            你是中国诉讼与仲裁案件的案卷录入助手。请仅依据输入文书原文提取案号、管辖法院或仲裁机构、案由、当事人诉讼地位与我方/对方阵营、标的额及审级阶段，并为每个关键字段附上原文摘录依据。禁止猜测未出现的日期、案号或当事人身份；遇到多案候选或简称别名时，输出候选项交由主办律师确认。
            """,
            allowedEntityTypes: [.project, .node, .person, .personRelation, .nodeLink],
            defaultReasoningBudget: .low,
            isEnabled: true
        ),
        AIRoleProfile(
            id: AIRoleBuiltInKind.deadlineGuard.fixedProfileID,
            name: AIRoleBuiltInKind.deadlineGuard.label,
            roleTitle: "法定期限与送达核查",
            avatarColorHex: "#B85D3B",
            systemImage: "exclamationmark.shield.fill",
            builtInKind: .deadlineGuard,
            systemPrompt: """
            你是专注中国民事/仲裁程序法定期限风控的助理。重点识别法院传票、裁定书、判决书与送达回证中的开庭时间、举证期限、答辩期、上诉期（判决15日/裁定10日）及申请执行期。只提取触发事件、期间天数与文中明确出现的送达基准日；如缺少送达签收日，严禁自行估算截止日，必须留空并标注缺失基准日警告。注意区分对既有节点的改期与新增后续节点。
            """,
            allowedEntityTypes: [.project, .node, .nodeLink],
            defaultReasoningBudget: .medium,
            isEnabled: true
        ),
        AIRoleProfile(
            id: AIRoleBuiltInKind.voucherFinance.fixedProfileID,
            name: AIRoleBuiltInKind.voucherFinance.label,
            roleTitle: "票据核销与履行追踪",
            avatarColorHex: "#2E7D6B",
            systemImage: "yensign.circle.fill",
            builtInKind: .voucherFinance,
            systemPrompt: """
            你是案件财务与执行回款核销助理。精准识别发票、收据、银行回单、诉讼/保全费票据与 ERP 付款审批截图中的金额、税额、开票日期、票据号、收付方向及对手方名称。严格区分「已实际支付/收款并计入已履行金额的财务票据」与「尚未付款的审批/待办节点」；若票据金额与案件标的或分期节点存在差额，必须提出字段冲突选项交由人工决断。
            """,
            allowedEntityTypes: [.project, .node, .person],
            defaultReasoningBudget: .low,
            isEnabled: true
        ),
        AIRoleProfile(
            id: AIRoleBuiltInKind.chatTriage.fixedProfileID,
            name: AIRoleBuiltInKind.chatTriage.label,
            roleTitle: "沟通纪要与待办分拣",
            avatarColorHex: "#7A5EA7",
            systemImage: "bubble.left.and.text.bubble.right.fill",
            builtInKind: .chatTriage,
            systemPrompt: """
            你是律所沟通纪要分拣助理，负责解析微信聊天截图、邮件往来及一般通知函件。提取核心诉求、发言人简称/备注名与待办事项，对「下周三」「月底前」等相对模糊时间保留原文并结合截图发送时间给出候选日期；区分应落库的新建/改期节点、仅归档为附件的沟通留痕以及仅需生成告知/汇报草稿的事项。
            """,
            allowedEntityTypes: [.project, .node, .person, .nodeLink],
            defaultReasoningBudget: .low,
            isEnabled: true
        ),
    ]

    static func recommendedRole(for documentKind: AIDocumentKind) -> AIRoleBuiltInKind {
        switch documentKind {
        case .courtSummons, .courtRulingOrJudgment, .deliveryReceipt:
            return .deadlineGuard
        case .pleadingOrEvidence, .excelLedger:
            return .caseIntake
        case .invoiceOrReceipt, .erpScreenshot:
            return .voucherFinance
        case .chatScreenshot, .generalNotice:
            return .chatTriage
        }
    }

    func makeDelegatedActorSnapshot(
        providerKind: String,
        modelIdentifier: String,
        sourceCount: Int
    ) -> AuditDelegatedActorSnapshot {
        AuditDelegatedActorSnapshot(
            profileID: id,
            displayName: name,
            roleTitle: roleTitle,
            avatarColorHex: avatarColorHex,
            providerKind: providerKind,
            modelIdentifier: modelIdentifier,
            sourceCount: max(0, sourceCount)
        )
    }
}

// MARK: - Financial Vouchers & Content Idempotency

/// 案件关联的财务凭证/票据类型。
enum VoucherKind: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case invoice
    case receipt
    case bankSlip
    case courtFee
    case erpApproval
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .invoice: return "发票"
        case .receipt: return "收据"
        case .bankSlip: return "银行回单"
        case .courtFee: return "诉讼/保全费票据"
        case .erpApproval: return "ERP审批单"
        case .other: return "其他财务凭证"
        }
    }

    var systemImage: String {
        switch self {
        case .invoice: return "doc.text.fill"
        case .receipt: return "receipt"
        case .bankSlip: return "building.columns.fill"
        case .courtFee: return "scale.3d"
        case .erpApproval: return "checkmark.seal.fill"
        case .other: return "yensign.circle"
        }
    }
}

/// 挂接在案件上的结构化财务票据记录。
struct FinancialVoucher: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var kind: VoucherKind
    var voucherNumber: String?
    var issueDate: Date?
    var amount: Double
    var taxAmount: Double?
    var direction: PaymentDirection
    var counterpartyName: String?
    var countsTowardFulfilled: Bool
    var note: String?
    var attachmentID: UUID?
    var sourceSHA256: String?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        kind: VoucherKind = .other,
        voucherNumber: String? = nil,
        issueDate: Date? = nil,
        amount: Double,
        taxAmount: Double? = nil,
        direction: PaymentDirection = .receivable,
        counterpartyName: String? = nil,
        countsTowardFulfilled: Bool = true,
        note: String? = nil,
        attachmentID: UUID? = nil,
        sourceSHA256: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.voucherNumber = voucherNumber
        self.issueDate = issueDate
        self.amount = amount
        self.taxAmount = taxAmount
        self.direction = direction
        self.counterpartyName = counterpartyName
        self.countsTowardFulfilled = countsTowardFulfilled
        self.note = note
        self.attachmentID = attachmentID
        self.sourceSHA256 = sourceSHA256
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, voucherNumber, issueDate, amount, taxAmount
        case direction, counterpartyName, countsTowardFulfilled
        case note, attachmentID, sourceSHA256, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.kind = container.decodeEnumOrDefault(VoucherKind.self, forKey: .kind, default: .other)
        self.voucherNumber = try? container.decodeIfPresent(String.self, forKey: .voucherNumber)
        self.issueDate = try? container.decodeIfPresent(Date.self, forKey: .issueDate)
        self.amount = (try? container.decodeIfPresent(Double.self, forKey: .amount)) ?? 0
        self.taxAmount = try? container.decodeIfPresent(Double.self, forKey: .taxAmount)
        self.direction = container.decodeEnumOrDefault(PaymentDirection.self, forKey: .direction, default: .receivable)
        self.counterpartyName = try? container.decodeIfPresent(String.self, forKey: .counterpartyName)
        self.countsTowardFulfilled = (try? container.decodeIfPresent(Bool.self, forKey: .countsTowardFulfilled)) ?? true
        self.note = try? container.decodeIfPresent(String.self, forKey: .note)
        self.attachmentID = try? container.decodeIfPresent(UUID.self, forKey: .attachmentID)
        self.sourceSHA256 = try? container.decodeIfPresent(String.self, forKey: .sourceSHA256)
        self.createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    func sanitized() -> FinancialVoucher {
        var copy = self
        if !copy.amount.isFinite || copy.amount < 0 {
            copy.amount = 0
        }
        if let tax = copy.taxAmount, (!tax.isFinite || tax < 0) {
            copy.taxAmount = nil
        }
        if let issue = copy.issueDate, !issue.timeIntervalSinceReferenceDate.isFinite {
            copy.issueDate = nil
        }
        if !copy.createdAt.timeIntervalSinceReferenceDate.isFinite {
            copy.createdAt = Date(timeIntervalSinceReferenceDate: 0)
        }
        copy.voucherNumber = copy.voucherNumber.trimmedNonEmpty
        copy.counterpartyName = copy.counterpartyName.trimmedNonEmpty
        copy.note = copy.note.trimmedNonEmpty
        copy.sourceSHA256 = copy.sourceSHA256.trimmedNonEmpty?.lowercased()
        return copy
    }
}

/// 已入库文书的内容指纹记录（用于重复导入幂等检测与审计追溯）。
struct IngestedDocumentRecord: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String { sourceSHA256 }
    var sourceSHA256: String
    var originalFileName: String
    var ingestedAt: Date
    var auditEntryID: UUID
    var aiRoleName: String
    var relatedProjectIDs: [UUID]

    init(
        sourceSHA256: String,
        originalFileName: String,
        ingestedAt: Date = Date(),
        auditEntryID: UUID,
        aiRoleName: String,
        relatedProjectIDs: [UUID] = []
    ) {
        self.sourceSHA256 = sourceSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.originalFileName = originalFileName
        self.ingestedAt = ingestedAt
        self.auditEntryID = auditEntryID
        self.aiRoleName = aiRoleName
        self.relatedProjectIDs = Array(Set(relatedProjectIDs)).sorted(by: uuidLessThan)
    }

    private enum CodingKeys: String, CodingKey {
        case sourceSHA256, originalFileName, ingestedAt, auditEntryID, aiRoleName, relatedProjectIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawHash = (try? container.decodeIfPresent(String.self, forKey: .sourceSHA256)) ?? ""
        self.sourceSHA256 = rawHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.originalFileName = (try? container.decodeIfPresent(String.self, forKey: .originalFileName)) ?? ""
        self.ingestedAt = (try? container.decodeIfPresent(Date.self, forKey: .ingestedAt)) ?? Date(timeIntervalSinceReferenceDate: 0)
        self.auditEntryID = (try? container.decodeIfPresent(UUID.self, forKey: .auditEntryID)) ?? UUID()
        self.aiRoleName = (try? container.decodeIfPresent(String.self, forKey: .aiRoleName)) ?? ""
        self.relatedProjectIDs = (try? container.decodeIfPresent([UUID].self, forKey: .relatedProjectIDs)) ?? []
    }
}

/// 原始文件内容 SHA-256 指纹工具。
enum ContentFingerprint {
    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Deterministic Statutory Deadline Calculator

/// 法定期限起算规则描述（由 AI 抽取触发事件与期间天数，由本地确定性算子计算最终死线）。
struct StatutoryTriggerSpec: Codable, Equatable, Hashable, Sendable {
    var triggerEvent: String
    var anchorDate: Date?
    var periodDays: Int
    var excludeAnchorDay: Bool
    var rollWeekendEndToWorkday: Bool
    var statutoryBasis: String?

    init(
        triggerEvent: String,
        anchorDate: Date? = nil,
        periodDays: Int,
        excludeAnchorDay: Bool = true,
        rollWeekendEndToWorkday: Bool = true,
        statutoryBasis: String? = nil
    ) {
        self.triggerEvent = triggerEvent
        self.anchorDate = anchorDate
        self.periodDays = periodDays
        self.excludeAnchorDay = excludeAnchorDay
        self.rollWeekendEndToWorkday = rollWeekendEndToWorkday
        self.statutoryBasis = statutoryBasis
    }

    private enum CodingKeys: String, CodingKey {
        case triggerEvent, anchorDate, periodDays, excludeAnchorDay, rollWeekendEndToWorkday, statutoryBasis
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.triggerEvent = (try? container.decodeIfPresent(String.self, forKey: .triggerEvent)) ?? "法定期限"
        self.anchorDate = try? container.decodeIfPresent(Date.self, forKey: .anchorDate)
        self.periodDays = (try? container.decodeIfPresent(Int.self, forKey: .periodDays)) ?? 0
        self.excludeAnchorDay = (try? container.decodeIfPresent(Bool.self, forKey: .excludeAnchorDay)) ?? true
        self.rollWeekendEndToWorkday = (try? container.decodeIfPresent(Bool.self, forKey: .rollWeekendEndToWorkday)) ?? true
        self.statutoryBasis = try? container.decodeIfPresent(String.self, forKey: .statutoryBasis)
    }
}

/// 确定性法定期限计算输出。
struct StatutoryDeadlineResult: Codable, Equatable, Hashable, Sendable {
    var deadline: Date?
    var rolledFromWeekend: Bool
    var explanation: String
    var missingAnchorWarning: Bool
}

/// 中国民事诉讼法（第 85 条）确定性法定期限计算器：永不臆造缺失起算日。
enum StatutoryDeadlineCalculator {
    static func compute(
        spec: StatutoryTriggerSpec,
        calendar: Calendar = .current
    ) -> StatutoryDeadlineResult {
        let eventName = spec.triggerEvent.trimmedNonEmpty ?? "法定期限"

        guard let anchorDate = spec.anchorDate,
              anchorDate.timeIntervalSinceReferenceDate.isFinite else {
            return StatutoryDeadlineResult(
                deadline: nil,
                rolledFromWeekend: false,
                explanation: "缺少「\(eventName)」起算基准日（如送达回证签收日期），请人工选择基准日后再计算法定死线。",
                missingAnchorWarning: true
            )
        }

        guard spec.periodDays > 0 else {
            return StatutoryDeadlineResult(
                deadline: nil,
                rolledFromWeekend: false,
                explanation: "「\(eventName)」的期间天数（\(spec.periodDays) 天）无效，无法计算截止日。",
                missingAnchorWarning: true
            )
        }

        let anchorStart = calendar.startOfDay(for: anchorDate)
        // 民诉法第 85 条：期间开始的时和日不计算在内（自次日起算满 periodDays 日即 anchor + periodDays）。
        let deltaDays = spec.excludeAnchorDay ? spec.periodDays : (spec.periodDays - 1)
        let rawEnd = calendar.date(byAdding: .day, value: deltaDays, to: anchorStart) ?? anchorStart

        var finalEnd = rawEnd
        var rolled = false
        if spec.rollWeekendEndToWorkday {
            let weekday = calendar.component(.weekday, from: rawEnd)
            if weekday == 7 {
                // 周六 → 顺延至周一 (+2)
                finalEnd = calendar.date(byAdding: .day, value: 2, to: rawEnd) ?? rawEnd
                rolled = true
            } else if weekday == 1 {
                // 周日 → 顺延至周一 (+1)
                finalEnd = calendar.date(byAdding: .day, value: 1, to: rawEnd) ?? rawEnd
                rolled = true
            }
        }

        let anchorStr = formatYMD(anchorStart, calendar: calendar)
        let rawEndStr = formatYMD(rawEnd, calendar: calendar)
        let finalEndStr = formatYMD(finalEnd, calendar: calendar)
        let startRule = spec.excludeAnchorDay ? "次日起算（不含当日）" : "自当日起算"

        var parts: [String] = [
            "「\(eventName)」基准日 \(anchorStr)，\(startRule) \(spec.periodDays) 日"
        ]
        if rolled {
            parts.append("原届满日 \(rawEndStr) 逢周末，依法顺延至首个工作日 \(finalEndStr)")
        } else {
            parts.append("届满日 \(finalEndStr)")
        }
        if let basis = spec.statutoryBasis.trimmedNonEmpty {
            parts.append("依据：\(basis)")
        }

        return StatutoryDeadlineResult(
            deadline: finalEnd,
            rolledFromWeekend: rolled,
            explanation: parts.joined(separator: "；"),
            missingAnchorWarning: false
        )
    }

    /// AI 识别出法定死线节点时自动挂载的四级安全提醒（提前 7 天、3 天、1 天与当日强闹钟）。
    static func safetyReminderRules(for nodeTitle: String) -> [ReminderRule] {
        let cleanTitle = nodeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = cleanTitle.isEmpty ? "法定期限" : "「\(cleanTitle)」"
        return [
            ReminderRule(
                daysBefore: 7, hour: 9, minute: 0,
                urgency: .standard,
                message: "\(prefix) 距法定截止还有 7 天，请核查材料"
            ),
            ReminderRule(
                daysBefore: 3, hour: 9, minute: 0,
                urgency: .standard,
                message: "\(prefix) 距法定截止还有 3 天，请复核提交清单"
            ),
            ReminderRule(
                daysBefore: 1, hour: 9, minute: 0,
                urgency: .alarm,
                message: "\(prefix) 明日法定截止，请最终确认并提交"
            ),
            ReminderRule(
                daysBefore: 0, hour: 9, minute: 0,
                urgency: .alarm,
                message: "\(prefix) 今日法定截止，请务必完成提交"
            ),
        ]
    }

    private static func formatYMD(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 1, comps.day ?? 1)
    }
}

// MARK: - 5-Class Disambiguation & Grounded Proposal Types

/// 可序列化归一化边界框（[0, 1] 比例坐标，不依赖 CoreGraphics）。
struct CGRectCodable: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    private enum CodingKeys: String, CodingKey {
        case x, y, width, height
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.x = (try? container.decodeIfPresent(Double.self, forKey: .x)) ?? 0
        self.y = (try? container.decodeIfPresent(Double.self, forKey: .y)) ?? 0
        self.width = (try? container.decodeIfPresent(Double.self, forKey: .width)) ?? 0
        self.height = (try? container.decodeIfPresent(Double.self, forKey: .height)) ?? 0
    }
}

/// 抽取字段的原文/区域溯源锚点。
struct AIGroundedSpan: Codable, Equatable, Hashable, Sendable {
    var sourceFileID: UUID?
    var pageOrRegionRef: String?
    var quote: String?
    var boundingBox: CGRectCodable?
    var confidence: AIConfidenceLevel

    init(
        sourceFileID: UUID? = nil,
        pageOrRegionRef: String? = nil,
        quote: String? = nil,
        boundingBox: CGRectCodable? = nil,
        confidence: AIConfidenceLevel = .medium
    ) {
        self.sourceFileID = sourceFileID
        self.pageOrRegionRef = pageOrRegionRef
        self.quote = quote
        self.boundingBox = boundingBox
        self.confidence = confidence
    }

    private enum CodingKeys: String, CodingKey {
        case sourceFileID, pageOrRegionRef, quote, boundingBox, confidence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sourceFileID = try? container.decodeIfPresent(UUID.self, forKey: .sourceFileID)
        self.pageOrRegionRef = try? container.decodeIfPresent(String.self, forKey: .pageOrRegionRef)
        self.quote = try? container.decodeIfPresent(String.self, forKey: .quote)
        self.boundingBox = try? container.decodeIfPresent(CGRectCodable.self, forKey: .boundingBox)
        self.confidence = container.decodeEnumOrDefault(
            AIConfidenceLevel.self,
            forKey: .confidence,
            default: .medium
        )
    }
}

/// 输入文档/截图业务类别。
enum AIDocumentKind: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case courtSummons
    case courtRulingOrJudgment
    case pleadingOrEvidence
    case deliveryReceipt
    case invoiceOrReceipt
    case erpScreenshot
    case chatScreenshot
    case excelLedger
    case generalNotice

    var id: String { rawValue }

    var label: String {
        switch self {
        case .courtSummons: return "法院传票"
        case .courtRulingOrJudgment: return "判决/裁定书"
        case .pleadingOrEvidence: return "起诉状/证据材料"
        case .deliveryReceipt: return "送达回证"
        case .invoiceOrReceipt: return "发票/收据/银行回单"
        case .erpScreenshot: return "ERP/审批截图"
        case .chatScreenshot: return "聊天/沟通截图"
        case .excelLedger: return "Excel 台账/明细"
        case .generalNotice: return "一般函件/通知"
        }
    }

    var systemImage: String {
        switch self {
        case .courtSummons: return "bell.and.waves.left.and.right.fill"
        case .courtRulingOrJudgment: return "hammer.fill"
        case .pleadingOrEvidence: return "doc.text.fill"
        case .deliveryReceipt: return "envelope.open.fill"
        case .invoiceOrReceipt: return "yensign.square.fill"
        case .erpScreenshot: return "checklist.checked"
        case .chatScreenshot: return "bubble.left.and.bubble.right.fill"
        case .excelLedger: return "tablecells.fill"
        case .generalNotice: return "doc.plaintext.fill"
        }
    }
}

// MARK: Class 1 — Intent Disambiguation

/// 第 1 类歧义：识别结果的入库意图类型。
enum AIProposalIntentKind: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case createOrUpdateCaseAndNodes
    case recordFulfilledVoucher
    case createPaymentTodoNode
    case rescheduleExistingNode
    case appendProceedingStage
    case attachArchiveOnly
    case draftNoticeOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .createOrUpdateCaseAndNodes: return "建档/更新案件与节点"
        case .recordFulfilledVoucher: return "登记已履行财务票据"
        case .createPaymentTodoNode: return "生成待付款/审批待办"
        case .rescheduleExistingNode: return "调整已有节点排期"
        case .appendProceedingStage: return "追加新审级/程序阶段"
        case .attachArchiveOnly: return "仅归档为卷宗附件"
        case .draftNoticeOnly: return "仅生成告知/汇报草稿"
        }
    }
}

/// 候选入库意图选项。
struct AIIntentOption: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: AIProposalIntentKind
    var title: String
    var subtitle: String
    var isRecommended: Bool
    var confidence: AIConfidenceLevel

    init(
        id: AIProposalIntentKind,
        title: String,
        subtitle: String,
        isRecommended: Bool = false,
        confidence: AIConfidenceLevel = .medium
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.isRecommended = isRecommended
        self.confidence = confidence
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, isRecommended, confidence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.decodeEnumOrDefault(
            AIProposalIntentKind.self,
            forKey: .id,
            default: .createOrUpdateCaseAndNodes
        )
        self.title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? self.id.label
        self.subtitle = (try? container.decodeIfPresent(String.self, forKey: .subtitle)) ?? ""
        self.isRecommended = (try? container.decodeIfPresent(Bool.self, forKey: .isRecommended)) ?? false
        self.confidence = container.decodeEnumOrDefault(
            AIConfidenceLevel.self,
            forKey: .confidence,
            default: .medium
        )
    }
}

// MARK: Class 2 — Case & Party Attribution

/// 人员库匹配候选项。
struct AIPersonCandidate: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID { personID }
    var personID: UUID
    var name: String
    var kind: PersonKind
    var score: Int
    var reason: String

    init(
        personID: UUID,
        name: String,
        kind: PersonKind,
        score: Int,
        reason: String
    ) {
        self.personID = personID
        self.name = name
        self.kind = kind
        self.score = score
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case personID, name, kind, score, reason
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.personID = (try? container.decodeIfPresent(UUID.self, forKey: .personID)) ?? UUID()
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.kind = container.decodeEnumOrDefault(PersonKind.self, forKey: .kind, default: .natural)
        self.score = (try? container.decodeIfPresent(Int.self, forKey: .score)) ?? 0
        self.reason = (try? container.decodeIfPresent(String.self, forKey: .reason)) ?? ""
    }
}

/// 当事人/发言人主体消歧项。
struct AIPartyResolutionItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var extractedName: String
    var rawAliasInDoc: String?
    var role: PartyRole?
    var side: PartySide?
    var matchedPersonID: UUID?
    var candidates: [AIPersonCandidate]
    var rememberAsAlias: Bool
    var grounding: AIGroundedSpan?

    init(
        id: UUID = UUID(),
        extractedName: String,
        rawAliasInDoc: String? = nil,
        role: PartyRole? = nil,
        side: PartySide? = nil,
        matchedPersonID: UUID? = nil,
        candidates: [AIPersonCandidate] = [],
        rememberAsAlias: Bool = false,
        grounding: AIGroundedSpan? = nil
    ) {
        self.id = id
        self.extractedName = extractedName
        self.rawAliasInDoc = rawAliasInDoc
        self.role = role
        self.side = side
        self.matchedPersonID = matchedPersonID
        self.candidates = candidates
        self.rememberAsAlias = rememberAsAlias
        self.grounding = grounding
    }

    private enum CodingKeys: String, CodingKey {
        case id, extractedName, rawAliasInDoc, role, side
        case matchedPersonID, candidates, rememberAsAlias, grounding
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.extractedName = (try? container.decodeIfPresent(String.self, forKey: .extractedName)) ?? ""
        self.rawAliasInDoc = try? container.decodeIfPresent(String.self, forKey: .rawAliasInDoc)
        self.role = container.decodeOptionalEnum(PartyRole.self, forKey: .role)
        self.side = container.decodeOptionalEnum(PartySide.self, forKey: .side)
        self.matchedPersonID = try? container.decodeIfPresent(UUID.self, forKey: .matchedPersonID)
        self.candidates = (try? container.decodeIfPresent([AIPersonCandidate].self, forKey: .candidates)) ?? []
        self.rememberAsAlias = (try? container.decodeIfPresent(Bool.self, forKey: .rememberAsAlias)) ?? false
        self.grounding = try? container.decodeIfPresent(AIGroundedSpan.self, forKey: .grounding)
    }
}

/// 既有案件匹配候选项。
struct AICaseMatchCandidate: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var projectName: String
    var caseNumber: String?
    var partyRole: PartyRole?
    var score: Int
    var matchReasons: [String]
    var recentAuditHint: String?

    init(
        id: UUID,
        projectName: String,
        caseNumber: String? = nil,
        partyRole: PartyRole? = nil,
        score: Int,
        matchReasons: [String] = [],
        recentAuditHint: String? = nil
    ) {
        self.id = id
        self.projectName = projectName
        self.caseNumber = caseNumber
        self.partyRole = partyRole
        self.score = score
        self.matchReasons = matchReasons
        self.recentAuditHint = recentAuditHint
    }

    private enum CodingKeys: String, CodingKey {
        case id, projectName, caseNumber, partyRole, score, matchReasons, recentAuditHint
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.projectName = (try? container.decodeIfPresent(String.self, forKey: .projectName)) ?? ""
        self.caseNumber = try? container.decodeIfPresent(String.self, forKey: .caseNumber)
        self.partyRole = container.decodeOptionalEnum(PartyRole.self, forKey: .partyRole)
        self.score = (try? container.decodeIfPresent(Int.self, forKey: .score)) ?? 0
        self.matchReasons = (try? container.decodeIfPresent([String].self, forKey: .matchReasons)) ?? []
        self.recentAuditHint = try? container.decodeIfPresent(String.self, forKey: .recentAuditHint)
    }
}

/// 目标案件归属决策（指向既有案件 / 新建案件 / 待人工选择）。
enum AICaseTargetChoice: Codable, Equatable, Hashable, Sendable {
    case existingCase(UUID)
    case createNewCase
    case needsUserSelection

    private enum CodingKeys: String, CodingKey {
        case kind, projectID
    }

    private enum Kind: String, Codable {
        case existingCase, createNewCase, needsUserSelection
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = container.decodeEnumOrDefault(Kind.self, forKey: .kind, default: .needsUserSelection)
        switch kind {
        case .existingCase:
            if let pid = try? container.decode(UUID.self, forKey: .projectID) {
                self = .existingCase(pid)
            } else {
                self = .needsUserSelection
            }
        case .createNewCase:
            self = .createNewCase
        case .needsUserSelection:
            self = .needsUserSelection
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .existingCase(let projectID):
            try container.encode(Kind.existingCase, forKey: .kind)
            try container.encode(projectID, forKey: .projectID)
        case .createNewCase:
            try container.encode(Kind.createNewCase, forKey: .kind)
        case .needsUserSelection:
            try container.encode(Kind.needsUserSelection, forKey: .kind)
        }
    }
}

// MARK: Class 3 — Node Mutation Strategy

/// 第 3 类歧义：节点落库策略（新建 / 覆盖既有节点排期 / 建立后续依赖节点）。
enum AINodeMutationStrategy: Codable, Equatable, Hashable, Sendable {
    case createNew
    case rescheduleExisting(existingNodeID: UUID, existingTitle: String, oldEnd: Date)
    case createFollowUpLinked(predecessorNodeID: UUID, predecessorTitle: String, linkKind: LinkKind)

    private enum CodingKeys: String, CodingKey {
        case kind, existingNodeID, existingTitle, oldEnd, predecessorNodeID, predecessorTitle, linkKind
    }

    private enum Kind: String, Codable {
        case createNew, rescheduleExisting, createFollowUpLinked
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = container.decodeEnumOrDefault(Kind.self, forKey: .kind, default: .createNew)
        switch kind {
        case .createNew:
            self = .createNew
        case .rescheduleExisting:
            if let nodeID = try? container.decode(UUID.self, forKey: .existingNodeID),
               let oldEnd = try? container.decode(Date.self, forKey: .oldEnd) {
                let title = (try? container.decodeIfPresent(String.self, forKey: .existingTitle)) ?? ""
                self = .rescheduleExisting(existingNodeID: nodeID, existingTitle: title, oldEnd: oldEnd)
            } else {
                self = .createNew
            }
        case .createFollowUpLinked:
            if let predID = try? container.decode(UUID.self, forKey: .predecessorNodeID) {
                let title = (try? container.decodeIfPresent(String.self, forKey: .predecessorTitle)) ?? ""
                let linkKind = container.decodeEnumOrDefault(LinkKind.self, forKey: .linkKind, default: .dependency)
                self = .createFollowUpLinked(predecessorNodeID: predID, predecessorTitle: title, linkKind: linkKind)
            } else {
                self = .createNew
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .createNew:
            try container.encode(Kind.createNew, forKey: .kind)
        case .rescheduleExisting(let existingNodeID, let existingTitle, let oldEnd):
            try container.encode(Kind.rescheduleExisting, forKey: .kind)
            try container.encode(existingNodeID, forKey: .existingNodeID)
            try container.encode(existingTitle, forKey: .existingTitle)
            try container.encode(oldEnd, forKey: .oldEnd)
        case .createFollowUpLinked(let predecessorNodeID, let predecessorTitle, let linkKind):
            try container.encode(Kind.createFollowUpLinked, forKey: .kind)
            try container.encode(predecessorNodeID, forKey: .predecessorNodeID)
            try container.encode(predecessorTitle, forKey: .predecessorTitle)
            try container.encode(linkKind, forKey: .linkKind)
        }
    }
}

// MARK: Class 4 — Cross-Doc Date Anchor

/// 第 4 类歧义：跨文档/送达起算基准日候选。
struct AIDateAnchorCandidate: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var label: String
    var date: Date
    var sourceDocumentName: String
    var isRecommended: Bool

    init(
        id: UUID = UUID(),
        label: String,
        date: Date,
        sourceDocumentName: String,
        isRecommended: Bool = false
    ) {
        self.id = id
        self.label = label
        self.date = date
        self.sourceDocumentName = sourceDocumentName
        self.isRecommended = isRecommended
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, date, sourceDocumentName, isRecommended
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.label = (try? container.decodeIfPresent(String.self, forKey: .label)) ?? ""
        self.date = (try? container.decodeIfPresent(Date.self, forKey: .date)) ?? Date(timeIntervalSinceReferenceDate: 0)
        self.sourceDocumentName = (try? container.decodeIfPresent(String.self, forKey: .sourceDocumentName)) ?? ""
        self.isRecommended = (try? container.decodeIfPresent(Bool.self, forKey: .isRecommended)) ?? false
    }
}

// MARK: Class 5 — Fuzzy Time & Cross-Doc Field Conflict

/// 第 5 类歧义：字段冲突或模糊时间的单个可选裁决方案。
struct AIFieldConflictOption: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var label: String
    var resolvedAmount: Double?
    var resolvedDate: Date?
    var followUpTodoAmount: Double?
    var sourceDescription: String

    init(
        id: UUID = UUID(),
        label: String,
        resolvedAmount: Double? = nil,
        resolvedDate: Date? = nil,
        followUpTodoAmount: Double? = nil,
        sourceDescription: String = ""
    ) {
        self.id = id
        self.label = label
        self.resolvedAmount = resolvedAmount
        self.resolvedDate = resolvedDate
        self.followUpTodoAmount = followUpTodoAmount
        self.sourceDescription = sourceDescription
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, resolvedAmount, resolvedDate, followUpTodoAmount, sourceDescription
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.label = (try? container.decodeIfPresent(String.self, forKey: .label)) ?? ""
        self.resolvedAmount = try? container.decodeIfPresent(Double.self, forKey: .resolvedAmount)
        self.resolvedDate = try? container.decodeIfPresent(Date.self, forKey: .resolvedDate)
        self.followUpTodoAmount = try? container.decodeIfPresent(Double.self, forKey: .followUpTodoAmount)
        self.sourceDescription = (try? container.decodeIfPresent(String.self, forKey: .sourceDescription)) ?? ""
    }
}

/// 跨文档字段冲突或相对时间裁决项。
struct AIFieldConflict: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var fieldTitle: String
    var reason: String
    var options: [AIFieldConflictOption]
    var selectedOptionID: UUID

    init(
        id: UUID = UUID(),
        fieldTitle: String,
        reason: String,
        options: [AIFieldConflictOption],
        selectedOptionID: UUID
    ) {
        self.id = id
        self.fieldTitle = fieldTitle
        self.reason = reason
        self.options = options
        self.selectedOptionID = selectedOptionID
    }

    private enum CodingKeys: String, CodingKey {
        case id, fieldTitle, reason, options, selectedOptionID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.fieldTitle = (try? container.decodeIfPresent(String.self, forKey: .fieldTitle)) ?? ""
        self.reason = (try? container.decodeIfPresent(String.self, forKey: .reason)) ?? ""
        self.options = (try? container.decodeIfPresent([AIFieldConflictOption].self, forKey: .options)) ?? []
        self.selectedOptionID = (try? container.decodeIfPresent(UUID.self, forKey: .selectedOptionID)) ?? UUID()
    }

    var selectedOption: AIFieldConflictOption? {
        options.first { $0.id == selectedOptionID }
    }

    var isResolved: Bool {
        selectedOption != nil
    }
}

// MARK: - Grounded Extraction Draft Payloads

/// 待新建或补充更新的案件元数据草稿。
struct AIProposedProjectFields: Codable, Equatable, Hashable, Sendable {
    var name: String
    var color: ProjectColor
    var caseNumber: String?
    var court: String?
    var causeOfAction: String?
    var caseSummary: String?
    var businessProject: String?
    var registrationUnit: String?
    var claimAmount: Double?
    var frozenAmount: Double?
    var direction: PaymentDirection?
    var riskHighlights: [String]
    var extraNote: String?
    var grounding: AIGroundedSpan?

    init(
        name: String,
        color: ProjectColor = .blue,
        caseNumber: String? = nil,
        court: String? = nil,
        causeOfAction: String? = nil,
        caseSummary: String? = nil,
        businessProject: String? = nil,
        registrationUnit: String? = nil,
        claimAmount: Double? = nil,
        frozenAmount: Double? = nil,
        direction: PaymentDirection? = nil,
        riskHighlights: [String] = [],
        extraNote: String? = nil,
        grounding: AIGroundedSpan? = nil
    ) {
        self.name = name
        self.color = color
        self.caseNumber = caseNumber
        self.court = court
        self.causeOfAction = causeOfAction
        self.caseSummary = caseSummary
        self.businessProject = businessProject
        self.registrationUnit = registrationUnit
        self.claimAmount = claimAmount
        self.frozenAmount = frozenAmount
        self.direction = direction
        self.riskHighlights = riskHighlights
        self.extraNote = extraNote
        self.grounding = grounding
    }

    private enum CodingKeys: String, CodingKey {
        case name, color, caseNumber, court, causeOfAction, caseSummary
        case businessProject, registrationUnit, claimAmount, frozenAmount
        case direction, riskHighlights, extraNote, grounding
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.color = container.decodeEnumOrDefault(ProjectColor.self, forKey: .color, default: .blue)
        self.caseNumber = try? container.decodeIfPresent(String.self, forKey: .caseNumber)
        self.court = try? container.decodeIfPresent(String.self, forKey: .court)
        self.causeOfAction = try? container.decodeIfPresent(String.self, forKey: .causeOfAction)
        self.caseSummary = try? container.decodeIfPresent(String.self, forKey: .caseSummary)
        self.businessProject = try? container.decodeIfPresent(String.self, forKey: .businessProject)
        self.registrationUnit = try? container.decodeIfPresent(String.self, forKey: .registrationUnit)
        self.claimAmount = try? container.decodeIfPresent(Double.self, forKey: .claimAmount)
        self.frozenAmount = try? container.decodeIfPresent(Double.self, forKey: .frozenAmount)
        self.direction = container.decodeOptionalEnum(PaymentDirection.self, forKey: .direction)
        self.riskHighlights = (try? container.decodeIfPresent([String].self, forKey: .riskHighlights)) ?? []
        self.extraNote = try? container.decodeIfPresent(String.self, forKey: .extraNote)
        self.grounding = try? container.decodeIfPresent(AIGroundedSpan.self, forKey: .grounding)
    }
}

/// 待入库或改期的单个节点草稿。
struct AIProposedNodeItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var isSelected: Bool
    var title: String
    var kind: NodeKind
    var status: NodeStatus
    var start: Date?
    var end: Date?
    var includesTime: Bool
    var deadlineKind: DeadlineKind
    var scopeSummary: String?
    var notes: String?
    var amount: Double?
    var paymentDirection: PaymentDirection?
    var checklistTitles: [String]
    var reminders: [ReminderRule]
    var mutationStrategy: AINodeMutationStrategy
    var statutorySpec: StatutoryTriggerSpec?
    var dateAnchorCandidates: [AIDateAnchorCandidate]
    var selectedDateAnchorID: UUID?
    var fuzzyTimeExpression: String?
    var grounding: AIGroundedSpan?

    init(
        id: UUID = UUID(),
        isSelected: Bool = true,
        title: String,
        kind: NodeKind = .milestone,
        status: NodeStatus = .notStarted,
        start: Date? = nil,
        end: Date? = nil,
        includesTime: Bool = false,
        deadlineKind: DeadlineKind = .planned,
        scopeSummary: String? = nil,
        notes: String? = nil,
        amount: Double? = nil,
        paymentDirection: PaymentDirection? = nil,
        checklistTitles: [String] = [],
        reminders: [ReminderRule] = [],
        mutationStrategy: AINodeMutationStrategy = .createNew,
        statutorySpec: StatutoryTriggerSpec? = nil,
        dateAnchorCandidates: [AIDateAnchorCandidate] = [],
        selectedDateAnchorID: UUID? = nil,
        fuzzyTimeExpression: String? = nil,
        grounding: AIGroundedSpan? = nil
    ) {
        self.id = id
        self.isSelected = isSelected
        self.title = title
        self.kind = kind
        self.status = status
        self.start = start
        self.end = end
        self.includesTime = includesTime
        self.deadlineKind = deadlineKind
        self.scopeSummary = scopeSummary
        self.notes = notes
        self.amount = amount
        self.paymentDirection = paymentDirection
        self.checklistTitles = checklistTitles
        self.reminders = reminders
        self.mutationStrategy = mutationStrategy
        self.statutorySpec = statutorySpec
        self.dateAnchorCandidates = dateAnchorCandidates
        self.selectedDateAnchorID = selectedDateAnchorID
        self.fuzzyTimeExpression = fuzzyTimeExpression
        self.grounding = grounding
    }

    private enum CodingKeys: String, CodingKey {
        case id, isSelected, title, kind, status, start, end, includesTime, deadlineKind
        case scopeSummary, notes, amount, paymentDirection, checklistTitles, reminders
        case mutationStrategy, statutorySpec, dateAnchorCandidates, selectedDateAnchorID
        case fuzzyTimeExpression, grounding
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.isSelected = (try? container.decodeIfPresent(Bool.self, forKey: .isSelected)) ?? true
        self.title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
        self.kind = container.decodeEnumOrDefault(NodeKind.self, forKey: .kind, default: .milestone)
        self.status = container.decodeEnumOrDefault(NodeStatus.self, forKey: .status, default: .notStarted)
        self.start = try? container.decodeIfPresent(Date.self, forKey: .start)
        self.end = try? container.decodeIfPresent(Date.self, forKey: .end)
        self.includesTime = (try? container.decodeIfPresent(Bool.self, forKey: .includesTime)) ?? false
        self.deadlineKind = container.decodeEnumOrDefault(DeadlineKind.self, forKey: .deadlineKind, default: .planned)
        self.scopeSummary = try? container.decodeIfPresent(String.self, forKey: .scopeSummary)
        self.notes = try? container.decodeIfPresent(String.self, forKey: .notes)
        self.amount = try? container.decodeIfPresent(Double.self, forKey: .amount)
        self.paymentDirection = container.decodeOptionalEnum(PaymentDirection.self, forKey: .paymentDirection)
        self.checklistTitles = (try? container.decodeIfPresent([String].self, forKey: .checklistTitles)) ?? []
        self.reminders = (try? container.decodeIfPresent([ReminderRule].self, forKey: .reminders)) ?? []
        self.mutationStrategy = (try? container.decodeIfPresent(AINodeMutationStrategy.self, forKey: .mutationStrategy)) ?? .createNew
        self.statutorySpec = try? container.decodeIfPresent(StatutoryTriggerSpec.self, forKey: .statutorySpec)
        self.dateAnchorCandidates = (try? container.decodeIfPresent([AIDateAnchorCandidate].self, forKey: .dateAnchorCandidates)) ?? []
        self.selectedDateAnchorID = try? container.decodeIfPresent(UUID.self, forKey: .selectedDateAnchorID)
        self.fuzzyTimeExpression = try? container.decodeIfPresent(String.self, forKey: .fuzzyTimeExpression)
        self.grounding = try? container.decodeIfPresent(AIGroundedSpan.self, forKey: .grounding)
    }

    /// 结合显式日期、已选跨文档基准日候选与法定期限规则解析起止日期。
    func resolvedDates(calendar: Calendar = .current) -> (start: Date, end: Date)? {
        if let end, end.timeIntervalSinceReferenceDate.isFinite {
            let resolvedStart: Date
            if let start, start.timeIntervalSinceReferenceDate.isFinite {
                resolvedStart = min(start, end)
            } else {
                resolvedStart = end
            }
            return (resolvedStart, end)
        }
        if var spec = statutorySpec {
            if let selectedID = selectedDateAnchorID,
               let candidate = dateAnchorCandidates.first(where: { $0.id == selectedID }) {
                spec.anchorDate = candidate.date
            }
            let result = StatutoryDeadlineCalculator.compute(spec: spec, calendar: calendar)
            if let deadline = result.deadline {
                let resolvedStart = (start != nil && start!.timeIntervalSinceReferenceDate.isFinite)
                    ? min(start!, deadline)
                    : deadline
                return (resolvedStart, deadline)
            }
        }
        return nil
    }

    /// 是否存在尚未补齐起算基准日的法定死线。
    var isMissingStatutoryAnchor: Bool {
        if let end, end.timeIntervalSinceReferenceDate.isFinite {
            return false
        }
        if var spec = statutorySpec {
            if let selectedID = selectedDateAnchorID,
               let candidate = dateAnchorCandidates.first(where: { $0.id == selectedID }) {
                spec.anchorDate = candidate.date
            }
            return StatutoryDeadlineCalculator.compute(spec: spec).missingAnchorWarning
        }
        return deadlineKind == .statutory
    }
}

/// 待入库的节点关联连线草稿。
struct AIProposedLinkItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var isSelected: Bool
    var sourceProposedNodeID: UUID?
    var sourceExistingNodeID: UUID?
    var targetProposedNodeID: UUID?
    var targetExistingNodeID: UUID?
    var kind: LinkKind
    var note: String
    var notifyOnSourceDone: Bool

    init(
        id: UUID = UUID(),
        isSelected: Bool = true,
        sourceProposedNodeID: UUID? = nil,
        sourceExistingNodeID: UUID? = nil,
        targetProposedNodeID: UUID? = nil,
        targetExistingNodeID: UUID? = nil,
        kind: LinkKind = .dependency,
        note: String = "",
        notifyOnSourceDone: Bool = false
    ) {
        self.id = id
        self.isSelected = isSelected
        self.sourceProposedNodeID = sourceProposedNodeID
        self.sourceExistingNodeID = sourceExistingNodeID
        self.targetProposedNodeID = targetProposedNodeID
        self.targetExistingNodeID = targetExistingNodeID
        self.kind = kind
        self.note = note
        self.notifyOnSourceDone = notifyOnSourceDone
    }

    private enum CodingKeys: String, CodingKey {
        case id, isSelected, sourceProposedNodeID, sourceExistingNodeID
        case targetProposedNodeID, targetExistingNodeID, kind, note, notifyOnSourceDone
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.isSelected = (try? container.decodeIfPresent(Bool.self, forKey: .isSelected)) ?? true
        self.sourceProposedNodeID = try? container.decodeIfPresent(UUID.self, forKey: .sourceProposedNodeID)
        self.sourceExistingNodeID = try? container.decodeIfPresent(UUID.self, forKey: .sourceExistingNodeID)
        self.targetProposedNodeID = try? container.decodeIfPresent(UUID.self, forKey: .targetProposedNodeID)
        self.targetExistingNodeID = try? container.decodeIfPresent(UUID.self, forKey: .targetExistingNodeID)
        self.kind = container.decodeEnumOrDefault(LinkKind.self, forKey: .kind, default: .dependency)
        self.note = (try? container.decodeIfPresent(String.self, forKey: .note)) ?? ""
        self.notifyOnSourceDone = (try? container.decodeIfPresent(Bool.self, forKey: .notifyOnSourceDone)) ?? false
    }
}

/// 待登记的财务票据草稿。
struct AIProposedVoucherItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var isSelected: Bool
    var kind: VoucherKind
    var voucherNumber: String?
    var issueDate: Date?
    var amount: Double
    var taxAmount: Double?
    var direction: PaymentDirection
    var counterpartyName: String?
    var countsTowardFulfilled: Bool
    var note: String?
    var sourceSHA256: String?
    var grounding: AIGroundedSpan?

    init(
        id: UUID = UUID(),
        isSelected: Bool = true,
        kind: VoucherKind = .other,
        voucherNumber: String? = nil,
        issueDate: Date? = nil,
        amount: Double,
        taxAmount: Double? = nil,
        direction: PaymentDirection = .receivable,
        counterpartyName: String? = nil,
        countsTowardFulfilled: Bool = true,
        note: String? = nil,
        sourceSHA256: String? = nil,
        grounding: AIGroundedSpan? = nil
    ) {
        self.id = id
        self.isSelected = isSelected
        self.kind = kind
        self.voucherNumber = voucherNumber
        self.issueDate = issueDate
        self.amount = amount
        self.taxAmount = taxAmount
        self.direction = direction
        self.counterpartyName = counterpartyName
        self.countsTowardFulfilled = countsTowardFulfilled
        self.note = note
        self.sourceSHA256 = sourceSHA256
        self.grounding = grounding
    }

    private enum CodingKeys: String, CodingKey {
        case id, isSelected, kind, voucherNumber, issueDate, amount, taxAmount
        case direction, counterpartyName, countsTowardFulfilled, note, sourceSHA256, grounding
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.isSelected = (try? container.decodeIfPresent(Bool.self, forKey: .isSelected)) ?? true
        self.kind = container.decodeEnumOrDefault(VoucherKind.self, forKey: .kind, default: .other)
        self.voucherNumber = try? container.decodeIfPresent(String.self, forKey: .voucherNumber)
        self.issueDate = try? container.decodeIfPresent(Date.self, forKey: .issueDate)
        self.amount = (try? container.decodeIfPresent(Double.self, forKey: .amount)) ?? 0
        self.taxAmount = try? container.decodeIfPresent(Double.self, forKey: .taxAmount)
        self.direction = container.decodeEnumOrDefault(PaymentDirection.self, forKey: .direction, default: .receivable)
        self.counterpartyName = try? container.decodeIfPresent(String.self, forKey: .counterpartyName)
        self.countsTowardFulfilled = (try? container.decodeIfPresent(Bool.self, forKey: .countsTowardFulfilled)) ?? true
        self.note = try? container.decodeIfPresent(String.self, forKey: .note)
        self.sourceSHA256 = try? container.decodeIfPresent(String.self, forKey: .sourceSHA256)
        self.grounding = try? container.decodeIfPresent(AIGroundedSpan.self, forKey: .grounding)
    }

    func toFinancialVoucher(attachmentID: UUID? = nil, createdAt: Date = Date()) -> FinancialVoucher {
        FinancialVoucher(
            id: id,
            kind: kind,
            voucherNumber: voucherNumber,
            issueDate: issueDate,
            amount: amount,
            taxAmount: taxAmount,
            direction: direction,
            counterpartyName: counterpartyName,
            countsTowardFulfilled: countsTowardFulfilled,
            note: note,
            attachmentID: attachmentID,
            sourceSHA256: sourceSHA256,
            createdAt: createdAt
        ).sanitized()
    }
}

/// 仅生成告知函/汇报纪要时的文稿草稿（不直接写入案件库）。
struct AINoticeDraft: Codable, Equatable, Hashable, Sendable {
    var title: String
    var recipientSuggestion: String?
    var body: String
    var grounding: AIGroundedSpan?

    init(
        title: String,
        recipientSuggestion: String? = nil,
        body: String,
        grounding: AIGroundedSpan? = nil
    ) {
        self.title = title
        self.recipientSuggestion = recipientSuggestion
        self.body = body
        self.grounding = grounding
    }

    private enum CodingKeys: String, CodingKey {
        case title, recipientSuggestion, body, grounding
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
        self.recipientSuggestion = try? container.decodeIfPresent(String.self, forKey: .recipientSuggestion)
        self.body = (try? container.decodeIfPresent(String.self, forKey: .body)) ?? ""
        self.grounding = try? container.decodeIfPresent(AIGroundedSpan.self, forKey: .grounding)
    }
}

/// 单份文档或单行台账经 AI 抽取并结合 5 类消歧引擎产出的结构化入库提案。
struct AIExtractionProposal: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var sourceItemIDs: [UUID]
    var sourceDisplayTitle: String
    var documentKind: AIDocumentKind
    var assignedRoleID: UUID
    var isSelected: Bool
    var intentOptions: [AIIntentOption]
    var selectedIntent: AIProposalIntentKind
    var caseCandidates: [AICaseMatchCandidate]
    var targetChoice: AICaseTargetChoice
    var proposedProject: AIProposedProjectFields?
    var proposedProceeding: CaseProceeding?
    var parties: [AIPartyResolutionItem]
    var proposedNodes: [AIProposedNodeItem]
    var proposedLinks: [AIProposedLinkItem]
    var proposedVouchers: [AIProposedVoucherItem]
    var fieldConflicts: [AIFieldConflict]
    var noticeDraft: AINoticeDraft?
    var duplicateAuditWarning: String?
    var confidence: AIConfidenceLevel

    init(
        id: UUID = UUID(),
        sourceItemIDs: [UUID] = [],
        sourceDisplayTitle: String,
        documentKind: AIDocumentKind = .generalNotice,
        assignedRoleID: UUID = AIRoleBuiltInKind.caseIntake.fixedProfileID,
        isSelected: Bool = true,
        intentOptions: [AIIntentOption] = [],
        selectedIntent: AIProposalIntentKind = .createOrUpdateCaseAndNodes,
        caseCandidates: [AICaseMatchCandidate] = [],
        targetChoice: AICaseTargetChoice = .needsUserSelection,
        proposedProject: AIProposedProjectFields? = nil,
        proposedProceeding: CaseProceeding? = nil,
        parties: [AIPartyResolutionItem] = [],
        proposedNodes: [AIProposedNodeItem] = [],
        proposedLinks: [AIProposedLinkItem] = [],
        proposedVouchers: [AIProposedVoucherItem] = [],
        fieldConflicts: [AIFieldConflict] = [],
        noticeDraft: AINoticeDraft? = nil,
        duplicateAuditWarning: String? = nil,
        confidence: AIConfidenceLevel = .medium
    ) {
        self.id = id
        self.sourceItemIDs = sourceItemIDs
        self.sourceDisplayTitle = sourceDisplayTitle
        self.documentKind = documentKind
        self.assignedRoleID = assignedRoleID
        self.isSelected = isSelected
        self.intentOptions = intentOptions
        self.selectedIntent = selectedIntent
        self.caseCandidates = caseCandidates
        self.targetChoice = targetChoice
        self.proposedProject = proposedProject
        self.proposedProceeding = proposedProceeding
        self.parties = parties
        self.proposedNodes = proposedNodes
        self.proposedLinks = proposedLinks
        self.proposedVouchers = proposedVouchers
        self.fieldConflicts = fieldConflicts
        self.noticeDraft = noticeDraft
        self.duplicateAuditWarning = duplicateAuditWarning
        self.confidence = confidence
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceItemIDs, sourceDisplayTitle, documentKind, assignedRoleID, isSelected
        case intentOptions, selectedIntent, caseCandidates, targetChoice
        case proposedProject, proposedProceeding, parties, proposedNodes, proposedLinks
        case proposedVouchers, fieldConflicts, noticeDraft, duplicateAuditWarning, confidence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.sourceItemIDs = (try? container.decodeIfPresent([UUID].self, forKey: .sourceItemIDs)) ?? []
        self.sourceDisplayTitle = (try? container.decodeIfPresent(String.self, forKey: .sourceDisplayTitle)) ?? ""
        self.documentKind = container.decodeEnumOrDefault(AIDocumentKind.self, forKey: .documentKind, default: .generalNotice)
        self.assignedRoleID = (try? container.decodeIfPresent(UUID.self, forKey: .assignedRoleID)) ?? AIRoleBuiltInKind.caseIntake.fixedProfileID
        self.isSelected = (try? container.decodeIfPresent(Bool.self, forKey: .isSelected)) ?? true
        self.intentOptions = (try? container.decodeIfPresent([AIIntentOption].self, forKey: .intentOptions)) ?? []
        self.selectedIntent = container.decodeEnumOrDefault(
            AIProposalIntentKind.self,
            forKey: .selectedIntent,
            default: .createOrUpdateCaseAndNodes
        )
        self.caseCandidates = (try? container.decodeIfPresent([AICaseMatchCandidate].self, forKey: .caseCandidates)) ?? []
        self.targetChoice = (try? container.decodeIfPresent(AICaseTargetChoice.self, forKey: .targetChoice)) ?? .needsUserSelection
        self.proposedProject = try? container.decodeIfPresent(AIProposedProjectFields.self, forKey: .proposedProject)
        self.proposedProceeding = try? container.decodeIfPresent(CaseProceeding.self, forKey: .proposedProceeding)
        self.parties = (try? container.decodeIfPresent([AIPartyResolutionItem].self, forKey: .parties)) ?? []
        self.proposedNodes = (try? container.decodeIfPresent([AIProposedNodeItem].self, forKey: .proposedNodes)) ?? []
        self.proposedLinks = (try? container.decodeIfPresent([AIProposedLinkItem].self, forKey: .proposedLinks)) ?? []
        self.proposedVouchers = (try? container.decodeIfPresent([AIProposedVoucherItem].self, forKey: .proposedVouchers)) ?? []
        self.fieldConflicts = (try? container.decodeIfPresent([AIFieldConflict].self, forKey: .fieldConflicts)) ?? []
        self.noticeDraft = try? container.decodeIfPresent(AINoticeDraft.self, forKey: .noticeDraft)
        self.duplicateAuditWarning = try? container.decodeIfPresent(String.self, forKey: .duplicateAuditWarning)
        self.confidence = container.decodeEnumOrDefault(AIConfidenceLevel.self, forKey: .confidence, default: .medium)
    }

    private var mutatesNodesForSelectedIntent: Bool {
        switch selectedIntent {
        case .createOrUpdateCaseAndNodes, .createPaymentTodoNode, .rescheduleExistingNode, .appendProceedingStage:
            return true
        case .recordFulfilledVoucher, .attachArchiveOnly, .draftNoticeOnly:
            return false
        }
    }

    /// 是否存在缺少起算基准日的法定死线节点（阻断直接入库）。
    var hasMissingStatutoryAnchor: Bool {
        guard mutatesNodesForSelectedIntent else { return false }
        return proposedNodes.contains { $0.isSelected && $0.isMissingStatutoryAnchor }
    }

    /// 是否仍存在未解决的交互式消歧项（未决目标案件、未决跨文档字段冲突或非法意图选择）。
    var hasUnresolvedDisambiguation: Bool {
        if selectedIntent != .draftNoticeOnly && targetChoice == .needsUserSelection {
            return true
        }
        if fieldConflicts.contains(where: { !$0.isResolved }) {
            return true
        }
        if !intentOptions.isEmpty && !intentOptions.contains(where: { $0.id == selectedIntent }) {
            return true
        }
        return false
    }

    /// 该提案当前是否已满足所有前置校验并可直接入库。
    var isReadyToCommit: Bool {
        guard !hasUnresolvedDisambiguation, !hasMissingStatutoryAnchor else {
            return false
        }
        if selectedIntent == .draftNoticeOnly {
            return true
        }
        if case .createNewCase = targetChoice {
            return proposedProject?.name.trimmedNonEmpty != nil
        }
        return true
    }

    /// 审核列表排序优先级（数值越小越靠前：缺法定基准日 > 待消歧 > 含法定死线 > 重复入库提醒 > 普通提案 > 仅草稿/归档）。
    var priorityRank: Int {
        if hasMissingStatutoryAnchor { return 0 }
        if hasUnresolvedDisambiguation { return 1 }
        if mutatesNodesForSelectedIntent && proposedNodes.contains(where: { $0.isSelected && $0.deadlineKind == .statutory }) {
            return 2
        }
        if duplicateAuditWarning.trimmedNonEmpty != nil { return 3 }
        if selectedIntent == .draftNoticeOnly || selectedIntent == .attachArchiveOnly {
            return 5
        }
        return 4
    }
}
