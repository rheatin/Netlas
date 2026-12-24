import Foundation

protocol AIHTTPTransport: Sendable {
    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionAIHTTPTransport: AIHTTPTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AIProviderError.networkError(error.localizedDescription)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIProviderError.invalidResponse("响应不是有效的 HTTPURLResponse")
        }
        return (data, httpResponse)
    }
}

struct AIProbeOutcome: Codable, Equatable, Hashable, Sendable {
    var protocolKind: AIProviderProtocol
    var normalizedBaseURL: String
    var vendorLabel: String
    var models: [String]
    var recommendedModel: String
    var supportsVision: Bool
    var supportsStructuredOutputs: Bool
    var suggestedPrivacyMode: AIPrivacyMode
}

struct AITokenUsage: Codable, Equatable, Hashable, Sendable {
    var inputTokens: Int
    var outputTokens: Int
    var toolCallsCount: Int
    var latencyMillis: Int

    var totalTokens: Int { inputTokens + outputTokens }

    init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        toolCallsCount: Int = 0,
        latencyMillis: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.toolCallsCount = toolCallsCount
        self.latencyMillis = latencyMillis
    }
}

struct AIExtractionResult<Payload: Decodable> {
    var payload: Payload
    var rawJSONText: String
    var usage: AITokenUsage
    var didRedactPII: Bool
    var piiPlaceholderCount: Int
    var didSendImages: Bool
    var modelUsed: String
}

enum AIProviderError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL(String)
    case missingModel
    case probeFailed(String)
    case httpError(statusCode: Int, body: String)
    case invalidResponse(String)
    case decodingFailed(String)
    case validationRetriesExhausted(lastError: String, rawText: String)
    case networkError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "无效的 AI 服务地址：\(raw)"
        case .missingModel:
            return "尚未配置可用模型名称，请先探测模型或手动填写模型 ID"
        case .probeFailed(let detail):
            return "未能自动探测到支持的 AI 协议端点：\(detail)"
        case .httpError(let statusCode, let body):
            let preview = String(body.prefix(240))
            return "AI 服务端返回 HTTP \(statusCode)：\(preview)"
        case .invalidResponse(let detail):
            return "AI 服务端响应格式无效：\(detail)"
        case .decodingFailed(let detail):
            return "结构化 JSON 解析失败：\(detail)"
        case .validationRetriesExhausted(let lastError, _):
            return "模型多次输出不符合 JSON 结构要求：\(lastError)"
        case .networkError(let detail):
            return "网络请求失败：\(detail)"
        }
    }
}

enum AIJSONExtractor {
    static func extractJSONString(from rawText: String) -> String? {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let fenceRange = text.range(of: "```") {
            let afterOpening = text[fenceRange.upperBound...]
            if let lineBreak = afterOpening.firstIndex(of: "\n") {
                let bodyStart = afterOpening.index(after: lineBreak)
                let remainder = afterOpening[bodyStart...]
                if let closingRange = remainder.range(of: "```") {
                    let fencedBody = String(remainder[..<closingRange.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !fencedBody.isEmpty {
                        text = fencedBody
                    }
                }
            }
        }

        if isValidJSON(text) {
            return text
        }

        if let balanced = extractBalancedBracketSlice(from: text, open: "{", close: "}"),
           isValidJSON(balanced) {
            return balanced
        }
        if let balanced = extractBalancedBracketSlice(from: text, open: "[", close: "]"),
           isValidJSON(balanced) {
            return balanced
        }
        return nil
    }

    private static func isValidJSON(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        return (try? JSONDecoder().decode(AIJSONValue.self, from: data)) != nil
    }

    private static func extractBalancedBracketSlice(
        from text: String,
        open: Character,
        close: Character
    ) -> String? {
        var startIndex: String.Index?
        var depth = 0
        var inString = false
        var escaped = false

        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == open {
                    if depth == 0 {
                        startIndex = idx
                    }
                    depth += 1
                } else if ch == close && depth > 0 {
                    depth -= 1
                    if depth == 0, let start = startIndex {
                        return String(text[start...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }
}

struct AIProviderClient: Sendable {
    static let anthropicAPIVersion = "2023-06-01"

    let transport: any AIHTTPTransport
    let requestTimeoutSeconds: TimeInterval

    init(
        transport: any AIHTTPTransport = URLSessionAIHTTPTransport(),
        requestTimeoutSeconds: TimeInterval = 90
    ) {
        self.transport = transport
        self.requestTimeoutSeconds = requestTimeoutSeconds
    }

    func probeAndDiscover(rawURL: String, apiKey: String?) async throws -> AIProbeOutcome {
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            throw AIProviderError.invalidURL(rawURL)
        }

        let detection = AIEndpointDetector.detect(from: trimmedURL, apiKeyHint: apiKey)
        let cleanedKey = apiKey.trimmedNonEmpty
        var failureNotes: [String] = []

        for proto in detection.probeOrder {
            do {
                switch proto {
                case .ollamaNative:
                    if let outcome = try await probeOllama(rawURL: trimmedURL, apiKey: cleanedKey, detection: detection) {
                        return outcome
                    }
                case .openAICompatible:
                    if let outcome = try await probeOpenAI(rawURL: trimmedURL, apiKey: cleanedKey, detection: detection) {
                        return outcome
                    }
                case .anthropicMessages:
                    if let outcome = try await probeAnthropic(rawURL: trimmedURL, apiKey: cleanedKey, detection: detection) {
                        return outcome
                    }
                }
            } catch {
                failureNotes.append("\(proto.rawValue): \(error.localizedDescription)")
            }
        }

        let detail = failureNotes.isEmpty ? "所有候选协议端点均无有效响应" : failureNotes.joined(separator: "；")
        throw AIProviderError.probeFailed(detail)
    }

    private func probeOllama(
        rawURL: String,
        apiKey: String?,
        detection: AIEndpointDetector.DetectionResult
    ) async throws -> AIProbeOutcome? {
        let base = AIProviderEndpointConfig.normalizeBaseURL(rawURL, for: .ollamaNative)
        guard let url = URL(string: "\(base)/api/tags") else {
            throw AIProviderError.invalidURL(rawURL)
        }

        var request = makeRequest(url: url, method: "GET")
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await transport.perform(request)
        guard (200...299).contains(response.statusCode) else {
            throw AIProviderError.httpError(
                statusCode: response.statusCode,
                body: String(decoding: data, as: UTF8.self)
            )
        }

        let decoded = try JSONDecoder().decode(AIJSONValue.self, from: data)
        guard let modelArray = decoded["models"]?.arrayValue else {
            throw AIProviderError.invalidResponse("Ollama /api/tags 响应缺少 models 字段")
        }
        let models = modelArray.compactMap { item -> String? in
            item["name"]?.stringValue.trimmedNonEmpty ?? item["model"]?.stringValue.trimmedNonEmpty
        }
        let recommended = Self.chooseRecommendedModel(from: models, protocolKind: .ollamaNative)
        let vision = Self.inferVisionSupport(modelName: recommended, allModels: models, protocolKind: .ollamaNative)
        let privacy: AIPrivacyMode = AIProviderEndpointConfig.isLoopbackHost(base)
            ? .localOffline
            : .cloudRedactedPII

        return AIProbeOutcome(
            protocolKind: .ollamaNative,
            normalizedBaseURL: base,
            vendorLabel: detection.protocolKind == .ollamaNative ? detection.vendorLabel : "Ollama 本地模型",
            models: models,
            recommendedModel: recommended,
            supportsVision: vision,
            supportsStructuredOutputs: true,
            suggestedPrivacyMode: privacy
        )
    }

    private func probeOpenAI(
        rawURL: String,
        apiKey: String?,
        detection: AIEndpointDetector.DetectionResult
    ) async throws -> AIProbeOutcome? {
        let base = AIProviderEndpointConfig.normalizeBaseURL(rawURL, for: .openAICompatible)
        let candidates = Self.openAIModelsProbeCandidates(for: base)
        var lastError: Error?

        for candidate in candidates {
            guard let url = URL(string: candidate.modelsURL) else { continue }
            var request = makeRequest(url: url, method: "GET")
            if let apiKey {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }

            do {
                let (data, response) = try await transport.perform(request)
                guard (200...299).contains(response.statusCode) else {
                    lastError = AIProviderError.httpError(
                        statusCode: response.statusCode,
                        body: String(decoding: data, as: UTF8.self)
                    )
                    continue
                }

                let decoded = try JSONDecoder().decode(AIJSONValue.self, from: data)
                let models: [String]
                if let dataArr = decoded["data"]?.arrayValue {
                    models = dataArr.compactMap { $0["id"]?.stringValue.trimmedNonEmpty }
                } else if let modelsArr = decoded["models"]?.arrayValue {
                    models = modelsArr.compactMap {
                        $0["id"]?.stringValue.trimmedNonEmpty ?? $0["name"]?.stringValue.trimmedNonEmpty
                    }
                } else {
                    lastError = AIProviderError.invalidResponse("OpenAI /models 响应缺少 data 数组")
                    continue
                }

                let recommended = Self.chooseRecommendedModel(from: models, protocolKind: .openAICompatible)
                let vision = Self.inferVisionSupport(modelName: recommended, allModels: models, protocolKind: .openAICompatible)
                let privacy: AIPrivacyMode = AIProviderEndpointConfig.isLoopbackHost(candidate.resolvedBaseURL)
                    ? .localOffline
                    : .cloudRedactedPII

                return AIProbeOutcome(
                    protocolKind: .openAICompatible,
                    normalizedBaseURL: candidate.resolvedBaseURL,
                    vendorLabel: detection.vendorLabel,
                    models: models,
                    recommendedModel: recommended,
                    supportsVision: vision,
                    supportsStructuredOutputs: true,
                    suggestedPrivacyMode: privacy
                )
            } catch {
                lastError = error
            }
        }

        if let lastError { throw lastError }
        return nil
    }

    private func probeAnthropic(
        rawURL: String,
        apiKey: String?,
        detection: AIEndpointDetector.DetectionResult
    ) async throws -> AIProbeOutcome? {
        let base = AIProviderEndpointConfig.normalizeBaseURL(rawURL, for: .anthropicMessages)
        guard let modelsURL = URL(string: "\(base)/v1/models") else {
            throw AIProviderError.invalidURL(rawURL)
        }

        var modelsReq = makeRequest(url: modelsURL, method: "GET")
        modelsReq.setValue(Self.anthropicAPIVersion, forHTTPHeaderField: "anthropic-version")
        if let apiKey {
            modelsReq.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }

        let (modelsData, modelsResp) = try await transport.perform(modelsReq)
        if (200...299).contains(modelsResp.statusCode),
           let decoded = try? JSONDecoder().decode(AIJSONValue.self, from: modelsData),
           let dataArr = decoded["data"]?.arrayValue {
            let models = dataArr.compactMap { $0["id"]?.stringValue.trimmedNonEmpty }
            let recommended = Self.chooseRecommendedModel(from: models, protocolKind: .anthropicMessages)
            let vision = Self.inferVisionSupport(modelName: recommended, allModels: models, protocolKind: .anthropicMessages)
            let privacy: AIPrivacyMode = AIProviderEndpointConfig.isLoopbackHost(base)
                ? .localOffline
                : .cloudRedactedPII
            return AIProbeOutcome(
                protocolKind: .anthropicMessages,
                normalizedBaseURL: base,
                vendorLabel: "Anthropic Claude",
                models: models,
                recommendedModel: recommended,
                supportsVision: vision,
                supportsStructuredOutputs: true,
                suggestedPrivacyMode: privacy
            )
        }

        // 部分 Anthropic 代理不开放 /v1/models（返回 404/405/501），回退轻量 /v1/messages 探测
        if [404, 405, 501].contains(modelsResp.statusCode),
           let messagesURL = URL(string: "\(base)/v1/messages") {
            var pingReq = makeRequest(url: messagesURL, method: "POST")
            pingReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            pingReq.setValue(Self.anthropicAPIVersion, forHTTPHeaderField: "anthropic-version")
            if let apiKey {
                pingReq.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
            let pingBody: AIJSONValue = .object([
                "model": .string("claude-sonnet-4-5"),
                "max_tokens": .int(1),
                "messages": .array([
                    .object([
                        "role": .string("user"),
                        "content": .string("ping"),
                    ]),
                ]),
            ])
            pingReq.httpBody = try JSONEncoder().encode(pingBody)

            let (pingData, pingResp) = try await transport.perform(pingReq)
            let decodedPing = try? JSONDecoder().decode(AIJSONValue.self, from: pingData)
            let isAnthropicSuccess = (200...299).contains(pingResp.statusCode)
                && (decodedPing?["type"]?.stringValue == "message" || decodedPing?["content"] != nil)
            let isAnthropicStructuredBadRequest = pingResp.statusCode == 400
                && decodedPing?["type"]?.stringValue == "error"
                && decodedPing?["error"]?["type"]?.stringValue == "invalid_request_error"

            if isAnthropicSuccess || isAnthropicStructuredBadRequest {
                let confirmedModel = decodedPing?["model"]?.stringValue.trimmedNonEmpty ?? "claude-sonnet-4-5"
                let fallbackModels = [confirmedModel, "claude-sonnet-4-5", "claude-3-7-sonnet-latest", "claude-3-5-haiku-latest"]
                var uniqueModels: [String] = []
                for m in fallbackModels where !uniqueModels.contains(m) {
                    uniqueModels.append(m)
                }
                let privacy: AIPrivacyMode = AIProviderEndpointConfig.isLoopbackHost(base)
                    ? .localOffline
                    : .cloudRedactedPII
                return AIProbeOutcome(
                    protocolKind: .anthropicMessages,
                    normalizedBaseURL: base,
                    vendorLabel: "Anthropic Claude",
                    models: uniqueModels,
                    recommendedModel: confirmedModel,
                    supportsVision: true,
                    supportsStructuredOutputs: true,
                    suggestedPrivacyMode: privacy
                )
            }
            throw AIProviderError.httpError(
                statusCode: pingResp.statusCode,
                body: String(decoding: pingData, as: UTF8.self)
            )
        }

        throw AIProviderError.httpError(
            statusCode: modelsResp.statusCode,
            body: String(decoding: modelsData, as: UTF8.self)
        )
    }

    func extractRawPayload<Payload: Decodable>(
        endpoint: AIProviderEndpointConfig,
        apiKey: String?,
        role: AIRoleProfile,
        documents: [PreparedIngestDocument],
        initialContext: String,
        responseSchemaDescription: String,
        toolRuntime: AILocalToolRuntime,
        payloadType: Payload.Type,
        reasoningBudget: AIReasoningBudget = .none,
        maxToolRounds: Int = 4,
        maxValidationRetries: Int = 2,
        knownSensitiveTerms: [String] = []
    ) async throws -> AIExtractionResult<Payload> {
        let modelName = role.preferredModelOverride.trimmedNonEmpty
            ?? endpoint.selectedModel.trimmedNonEmpty
            ?? endpoint.discoveredModels.first?.trimmedNonEmpty
        guard let modelName else {
            throw AIProviderError.missingModel
        }

        let startDate = Date()
        let effectiveReasoningBudget = reasoningBudget
        let shouldRedactPII = !endpoint.isLoopbackHost && endpoint.privacyMode.requiresPIIRedaction
        let shouldSendImages = endpoint.supportsVision && endpoint.privacyMode.allowsImageUpload

        let redactor = PIIRedactor(knownSensitiveTerms: knownSensitiveTerms)
        var redactionMap = PIIRedactionMap()

        let outgoingInitialContext: String
        if shouldRedactPII {
            outgoingInitialContext = redactor.redact(initialContext, into: &redactionMap)
        } else {
            outgoingInitialContext = initialContext
        }

        var attachedBase64JPEGs: [String] = []
        if shouldSendImages {
            for doc in documents {
                let sortedPages = doc.previewJPEGDataByPage.keys.sorted()
                for pageNum in sortedPages {
                    if let jpeg = doc.previewJPEGDataByPage[pageNum], !jpeg.isEmpty {
                        attachedBase64JPEGs.append(jpeg.base64EncodedString())
                        if attachedBase64JPEGs.count >= 4 { break }
                    }
                }
                if attachedBase64JPEGs.count >= 4 { break }
            }
        }

        let systemPrompt = buildSystemPrompt(role: role, schemaDescription: responseSchemaDescription)
        let tools = AILocalToolRuntime.toolDefinitions

        var conversation: [WireTurn] = [
            .user(text: outgoingInitialContext, base64JPEGs: attachedBase64JPEGs),
        ]

        var totalInputTokens = 0
        var totalOutputTokens = 0
        var totalToolCalls = 0
        var toolRoundsUsed = 0
        var validationRetriesUsed = 0
        var allowOpenAIReasoningEffort = endpoint.protocolKind == .openAICompatible && effectiveReasoningBudget != .none
        var lastValidationError = ""
        var lastRawText = ""

        let maxIterations = max(1, maxToolRounds) + max(0, maxValidationRetries) + 2

        for _ in 0..<maxIterations {
            let allowToolsThisTurn = (toolRoundsUsed < maxToolRounds) && (validationRetriesUsed == 0)
            let activeTools = allowToolsThisTurn ? tools : []
            var request = try buildWireRequest(
                endpoint: endpoint,
                apiKey: apiKey.trimmedNonEmpty,
                model: modelName,
                systemPrompt: systemPrompt,
                turns: conversation,
                tools: activeTools,
                reasoningBudget: effectiveReasoningBudget,
                includeOpenAIReasoningEffort: allowOpenAIReasoningEffort
            )

            var (data, httpResponse) = try await transport.perform(request)
            if httpResponse.statusCode == 400 && allowOpenAIReasoningEffort {
                let errorBody = String(decoding: data, as: UTF8.self)
                if Self.isUnsupportedReasoningEffortError(body: errorBody) {
                    allowOpenAIReasoningEffort = false
                    request = try buildWireRequest(
                        endpoint: endpoint,
                        apiKey: apiKey.trimmedNonEmpty,
                        model: modelName,
                        systemPrompt: systemPrompt,
                        turns: conversation,
                        tools: activeTools,
                        reasoningBudget: effectiveReasoningBudget,
                        includeOpenAIReasoningEffort: false
                    )
                    (data, httpResponse) = try await transport.perform(request)
                }
            }

            guard (200...299).contains(httpResponse.statusCode) else {
                throw AIProviderError.httpError(
                    statusCode: httpResponse.statusCode,
                    body: String(decoding: data, as: UTF8.self)
                )
            }

            let parsedTurn = try parseWireResponse(data: data, protocolKind: endpoint.protocolKind)
            totalInputTokens += parsedTurn.inputTokens
            totalOutputTokens += parsedTurn.outputTokens

            if !parsedTurn.toolCalls.isEmpty && toolRoundsUsed < maxToolRounds {
                toolRoundsUsed += 1
                conversation.append(.assistant(text: parsedTurn.text, toolCalls: parsedTurn.toolCalls))

                var results: [WireToolResult] = []
                results.reserveCapacity(parsedTurn.toolCalls.count)
                for call in parsedTurn.toolCalls {
                    totalToolCalls += 1
                    let localArgs: String
                    if shouldRedactPII,
                       let argsData = call.argumentsJSON.data(using: .utf8),
                       let parsedArgs = try? JSONDecoder().decode(AIJSONValue.self, from: argsData) {
                        localArgs = redactionMap.rehydrateJSONValue(parsedArgs).compactJSONString()
                    } else if shouldRedactPII {
                        localArgs = redactionMap.rehydrate(call.argumentsJSON)
                    } else {
                        localArgs = call.argumentsJSON
                    }
                    let rawToolOutput = toolRuntime.executeToolCall(
                        name: call.name,
                        argumentsJSON: localArgs
                    )
                    let outgoingToolOutput = shouldRedactPII
                        ? redactor.redact(rawToolOutput, into: &redactionMap)
                        : rawToolOutput
                    results.append(WireToolResult(
                        toolCallID: call.id,
                        toolName: call.name,
                        content: outgoingToolOutput
                    ))
                }
                conversation.append(.toolResults(results))
                continue
            }

            lastRawText = parsedTurn.text
            do {
                let (decodedPayload, finalJSONText) = try decodeAndRehydratePayload(
                    rawText: parsedTurn.text,
                    payloadType: payloadType,
                    redactionMap: shouldRedactPII ? redactionMap : nil
                )
                let elapsedMs = max(0, Int((Date().timeIntervalSince(startDate) * 1000.0).rounded()))
                return AIExtractionResult(
                    payload: decodedPayload,
                    rawJSONText: finalJSONText,
                    usage: AITokenUsage(
                        inputTokens: totalInputTokens,
                        outputTokens: totalOutputTokens,
                        toolCallsCount: totalToolCalls,
                        latencyMillis: elapsedMs
                    ),
                    didRedactPII: shouldRedactPII && !redactionMap.isEmpty,
                    piiPlaceholderCount: redactionMap.placeholderCount,
                    didSendImages: !attachedBase64JPEGs.isEmpty,
                    modelUsed: modelName
                )
            } catch {
                lastValidationError = error.localizedDescription
                if validationRetriesUsed < maxValidationRetries {
                    validationRetriesUsed += 1
                    conversation.append(.assistant(text: parsedTurn.text, toolCalls: []))
                    conversation.append(.user(
                        text: """
                        你上一次返回的 JSON 校验失败，具体错误如下：
                        \(lastValidationError)

                        请严格按照约定的 JSON Schema 修正，且仅输出合法的单个 JSON 对象，不要包含 Markdown 代码围栏或额外解释文字。
                        """,
                        base64JPEGs: []
                    ))
                    continue
                }
                throw AIProviderError.validationRetriesExhausted(
                    lastError: lastValidationError,
                    rawText: lastRawText
                )
            }
        }

        throw AIProviderError.validationRetriesExhausted(
            lastError: lastValidationError.isEmpty ? "超出最大推理轮次限制" : lastValidationError,
            rawText: lastRawText
        )
    }

    private struct WireToolCall {
        var id: String
        var name: String
        var argumentsJSON: String
    }

    private struct WireToolResult {
        var toolCallID: String
        var toolName: String
        var content: String
    }

    private enum WireTurn {
        case user(text: String, base64JPEGs: [String])
        case assistant(text: String, toolCalls: [WireToolCall])
        case toolResults([WireToolResult])
    }

    private struct ParsedWireResponse {
        var text: String
        var toolCalls: [WireToolCall]
        var inputTokens: Int
        var outputTokens: Int
    }

    private func buildWireRequest(
        endpoint: AIProviderEndpointConfig,
        apiKey: String?,
        model: String,
        systemPrompt: String,
        turns: [WireTurn],
        tools: [AIToolDefinition],
        reasoningBudget: AIReasoningBudget,
        includeOpenAIReasoningEffort: Bool
    ) throws -> URLRequest {
        switch endpoint.protocolKind {
        case .openAICompatible:
            return try buildOpenAIRequest(
                endpoint: endpoint,
                apiKey: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                turns: turns,
                tools: tools,
                reasoningBudget: reasoningBudget,
                includeReasoningEffort: includeOpenAIReasoningEffort
            )
        case .anthropicMessages:
            return try buildAnthropicRequest(
                endpoint: endpoint,
                apiKey: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                turns: turns,
                tools: tools
            )
        case .ollamaNative:
            return try buildOllamaRequest(
                endpoint: endpoint,
                apiKey: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                turns: turns,
                tools: tools,
                reasoningBudget: reasoningBudget
            )
        }
    }

    private func buildOpenAIRequest(
        endpoint: AIProviderEndpointConfig,
        apiKey: String?,
        model: String,
        systemPrompt: String,
        turns: [WireTurn],
        tools: [AIToolDefinition],
        reasoningBudget: AIReasoningBudget,
        includeReasoningEffort: Bool
    ) throws -> URLRequest {
        let base = AIProviderEndpointConfig.normalizeBaseURL(endpoint.baseURL, for: .openAICompatible)
        let endpointString = Self.openAIChatCompletionsURL(for: base)
        guard let url = URL(string: endpointString) else {
            throw AIProviderError.invalidURL(endpoint.baseURL)
        }

        var messages: [AIJSONValue] = [
            .object([
                "role": .string("system"),
                "content": .string(systemPrompt),
            ]),
        ]

        for turn in turns {
            switch turn {
            case .user(let text, let base64JPEGs):
                if base64JPEGs.isEmpty {
                    messages.append(.object([
                        "role": .string("user"),
                        "content": .string(text),
                    ]))
                } else {
                    var contentParts: [AIJSONValue] = [
                        .object([
                            "type": .string("text"),
                            "text": .string(text),
                        ]),
                    ]
                    for b64 in base64JPEGs {
                        contentParts.append(.object([
                            "type": .string("image_url"),
                            "image_url": .object([
                                "url": .string("data:image/jpeg;base64,\(b64)"),
                            ]),
                        ]))
                    }
                    messages.append(.object([
                        "role": .string("user"),
                        "content": .array(contentParts),
                    ]))
                }

            case .assistant(let text, let toolCalls):
                var msg: [String: AIJSONValue] = [
                    "role": .string("assistant"),
                    "content": text.isEmpty && !toolCalls.isEmpty ? .null : .string(text),
                ]
                if !toolCalls.isEmpty {
                    msg["tool_calls"] = .array(toolCalls.map { call in
                        .object([
                            "id": .string(call.id),
                            "type": .string("function"),
                            "function": .object([
                                "name": .string(call.name),
                                "arguments": .string(call.argumentsJSON),
                            ]),
                        ])
                    })
                }
                messages.append(.object(msg))

            case .toolResults(let results):
                for result in results {
                    messages.append(.object([
                        "role": .string("tool"),
                        "tool_call_id": .string(result.toolCallID),
                        "content": .string(result.content),
                    ]))
                }
            }
        }

        var body: [String: AIJSONValue] = [
            "model": .string(model),
            "messages": .array(messages),
            "temperature": .double(0.1),
        ]
        if includeReasoningEffort && reasoningBudget != .none {
            body["reasoning_effort"] = .string(reasoningBudget.rawValue)
        }
        if !tools.isEmpty {
            body["tools"] = .array(tools.map(\.openAIWireValue))
        } else if endpoint.supportsStructuredOutputs {
            body["response_format"] = .object(["type": .string("json_object")])
        }

        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(AIJSONValue.object(body))
        return request
    }

    private func buildAnthropicRequest(
        endpoint: AIProviderEndpointConfig,
        apiKey: String?,
        model: String,
        systemPrompt: String,
        turns: [WireTurn],
        tools: [AIToolDefinition]
    ) throws -> URLRequest {
        let base = AIProviderEndpointConfig.normalizeBaseURL(endpoint.baseURL, for: .anthropicMessages)
        guard let url = URL(string: "\(base)/v1/messages") else {
            throw AIProviderError.invalidURL(endpoint.baseURL)
        }

        var messages: [AIJSONValue] = []
        for turn in turns {
            switch turn {
            case .user(let text, let base64JPEGs):
                if base64JPEGs.isEmpty {
                    messages.append(.object([
                        "role": .string("user"),
                        "content": .string(text),
                    ]))
                } else {
                    var blocks: [AIJSONValue] = [
                        .object([
                            "type": .string("text"),
                            "text": .string(text),
                        ]),
                    ]
                    for b64 in base64JPEGs {
                        blocks.append(.object([
                            "type": .string("image"),
                            "source": .object([
                                "type": .string("base64"),
                                "media_type": .string("image/jpeg"),
                                "data": .string(b64),
                            ]),
                        ]))
                    }
                    messages.append(.object([
                        "role": .string("user"),
                        "content": .array(blocks),
                    ]))
                }

            case .assistant(let text, let toolCalls):
                var blocks: [AIJSONValue] = []
                if !text.isEmpty {
                    blocks.append(.object([
                        "type": .string("text"),
                        "text": .string(text),
                    ]))
                }
                for call in toolCalls {
                    let inputValue: AIJSONValue
                    if let data = call.argumentsJSON.data(using: .utf8),
                       let parsed = try? JSONDecoder().decode(AIJSONValue.self, from: data),
                       parsed.objectValue != nil {
                        inputValue = parsed
                    } else {
                        inputValue = .object([:])
                    }
                    blocks.append(.object([
                        "type": .string("tool_use"),
                        "id": .string(call.id),
                        "name": .string(call.name),
                        "input": inputValue,
                    ]))
                }
                messages.append(.object([
                    "role": .string("assistant"),
                    "content": .array(blocks),
                ]))

            case .toolResults(let results):
                let blocks: [AIJSONValue] = results.map { result in
                    .object([
                        "type": .string("tool_result"),
                        "tool_use_id": .string(result.toolCallID),
                        "content": .string(result.content),
                    ])
                }
                messages.append(.object([
                    "role": .string("user"),
                    "content": .array(blocks),
                ]))
            }
        }

        var body: [String: AIJSONValue] = [
            "model": .string(model),
            "max_tokens": .int(4096),
            "system": .string(systemPrompt),
            "messages": .array(messages),
            "temperature": .double(0.1),
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools.map(\.anthropicWireValue))
        }

        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.anthropicAPIVersion, forHTTPHeaderField: "anthropic-version")
        if let apiKey {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }
        request.httpBody = try JSONEncoder().encode(AIJSONValue.object(body))
        return request
    }

    private func buildOllamaRequest(
        endpoint: AIProviderEndpointConfig,
        apiKey: String?,
        model: String,
        systemPrompt: String,
        turns: [WireTurn],
        tools: [AIToolDefinition],
        reasoningBudget: AIReasoningBudget
    ) throws -> URLRequest {
        let base = AIProviderEndpointConfig.normalizeBaseURL(endpoint.baseURL, for: .ollamaNative)
        guard let url = URL(string: "\(base)/api/chat") else {
            throw AIProviderError.invalidURL(endpoint.baseURL)
        }

        var messages: [AIJSONValue] = [
            .object([
                "role": .string("system"),
                "content": .string(systemPrompt),
            ]),
        ]

        for turn in turns {
            switch turn {
            case .user(let text, let base64JPEGs):
                var msg: [String: AIJSONValue] = [
                    "role": .string("user"),
                    "content": .string(text),
                ]
                if !base64JPEGs.isEmpty {
                    msg["images"] = .array(base64JPEGs.map { .string($0) })
                }
                messages.append(.object(msg))

            case .assistant(let text, let toolCalls):
                var msg: [String: AIJSONValue] = [
                    "role": .string("assistant"),
                    "content": .string(text),
                ]
                if !toolCalls.isEmpty {
                    msg["tool_calls"] = .array(toolCalls.map { call in
                        let argsObj: AIJSONValue
                        if let data = call.argumentsJSON.data(using: .utf8),
                           let parsed = try? JSONDecoder().decode(AIJSONValue.self, from: data),
                           parsed.objectValue != nil {
                            argsObj = parsed
                        } else {
                            argsObj = .object([:])
                        }
                        return .object([
                            "function": .object([
                                "name": .string(call.name),
                                "arguments": argsObj,
                            ]),
                        ])
                    })
                }
                messages.append(.object(msg))

            case .toolResults(let results):
                for result in results {
                    messages.append(.object([
                        "role": .string("tool"),
                        "content": .string(result.content),
                    ]))
                }
            }
        }

        var body: [String: AIJSONValue] = [
            "model": .string(model),
            "stream": .bool(false),
            "messages": .array(messages),
            "options": .object([
                "temperature": .double(0.1),
            ]),
        ]
        if reasoningBudget == .none {
            body["think"] = .bool(false)
        }
        if !tools.isEmpty {
            body["tools"] = .array(tools.map(\.ollamaWireValue))
        } else if endpoint.supportsStructuredOutputs {
            body["format"] = .string("json")
        }

        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(AIJSONValue.object(body))
        return request
    }

    private func parseWireResponse(
        data: Data,
        protocolKind: AIProviderProtocol
    ) throws -> ParsedWireResponse {
        let root: AIJSONValue
        do {
            root = try JSONDecoder().decode(AIJSONValue.self, from: data)
        } catch {
            throw AIProviderError.invalidResponse("响应不是合法 JSON：\(error.localizedDescription)")
        }

        switch protocolKind {
        case .openAICompatible:
            guard let firstChoice = root["choices"]?.arrayValue?.first,
                  let message = firstChoice["message"] else {
                throw AIProviderError.invalidResponse("OpenAI 响应缺少 choices[0].message")
            }
            let text: String
            if let s = message["content"]?.stringValue {
                text = s
            } else if let parts = message["content"]?.arrayValue {
                text = parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            } else {
                text = ""
            }
            var toolCalls: [WireToolCall] = []
            if let rawCalls = message["tool_calls"]?.arrayValue {
                for (idx, item) in rawCalls.enumerated() {
                    guard let fn = item["function"],
                          let name = fn["name"]?.stringValue.trimmedNonEmpty else { continue }
                    let callID = item["id"]?.stringValue.trimmedNonEmpty ?? "call_\(idx + 1)"
                    let argsJSON: String
                    if let argStr = fn["arguments"]?.stringValue {
                        argsJSON = argStr
                    } else if let argVal = fn["arguments"] {
                        argsJSON = argVal.compactJSONString()
                    } else {
                        argsJSON = "{}"
                    }
                    toolCalls.append(WireToolCall(id: callID, name: name, argumentsJSON: argsJSON))
                }
            }
            let inputTokens = root["usage"]?["prompt_tokens"]?.intValue ?? 0
            let outputTokens = root["usage"]?["completion_tokens"]?.intValue ?? 0
            return ParsedWireResponse(
                text: text,
                toolCalls: toolCalls,
                inputTokens: inputTokens,
                outputTokens: outputTokens
            )

        case .anthropicMessages:
            guard let contentBlocks = root["content"]?.arrayValue else {
                throw AIProviderError.invalidResponse("Anthropic 响应缺少 content 数组")
            }
            var textParts: [String] = []
            var toolCalls: [WireToolCall] = []
            for (idx, block) in contentBlocks.enumerated() {
                switch block["type"]?.stringValue {
                case "text":
                    if let t = block["text"]?.stringValue {
                        textParts.append(t)
                    }
                case "tool_use":
                    if let name = block["name"]?.stringValue.trimmedNonEmpty {
                        let callID = block["id"]?.stringValue.trimmedNonEmpty ?? "toolu_\(idx + 1)"
                        let argsJSON = block["input"]?.compactJSONString() ?? "{}"
                        toolCalls.append(WireToolCall(id: callID, name: name, argumentsJSON: argsJSON))
                    }
                default:
                    break
                }
            }
            let inputTokens = root["usage"]?["input_tokens"]?.intValue ?? 0
            let outputTokens = root["usage"]?["output_tokens"]?.intValue ?? 0
            return ParsedWireResponse(
                text: textParts.joined(separator: "\n"),
                toolCalls: toolCalls,
                inputTokens: inputTokens,
                outputTokens: outputTokens
            )

        case .ollamaNative:
            guard let message = root["message"] else {
                throw AIProviderError.invalidResponse("Ollama 响应缺少 message 字段")
            }
            let text = message["content"]?.stringValue ?? ""
            var toolCalls: [WireToolCall] = []
            if let rawCalls = message["tool_calls"]?.arrayValue {
                for (idx, item) in rawCalls.enumerated() {
                    guard let fn = item["function"],
                          let name = fn["name"]?.stringValue.trimmedNonEmpty else { continue }
                    let callID = item["id"]?.stringValue.trimmedNonEmpty ?? "ollama_call_\(idx + 1)"
                    let argsJSON: String
                    if let argStr = fn["arguments"]?.stringValue {
                        argsJSON = argStr
                    } else if let argVal = fn["arguments"] {
                        argsJSON = argVal.compactJSONString()
                    } else {
                        argsJSON = "{}"
                    }
                    toolCalls.append(WireToolCall(id: callID, name: name, argumentsJSON: argsJSON))
                }
            }
            let inputTokens = root["prompt_eval_count"]?.intValue ?? 0
            let outputTokens = root["eval_count"]?.intValue ?? 0
            return ParsedWireResponse(
                text: text,
                toolCalls: toolCalls,
                inputTokens: inputTokens,
                outputTokens: outputTokens
            )
        }
    }

    private func decodeAndRehydratePayload<Payload: Decodable>(
        rawText: String,
        payloadType: Payload.Type,
        redactionMap: PIIRedactionMap?
    ) throws -> (Payload, String) {
        guard let extractedJSON = AIJSONExtractor.extractJSONString(from: rawText),
              let extractedData = extractedJSON.data(using: .utf8) else {
            throw AIProviderError.decodingFailed("输出中未找到合法 JSON 对象")
        }

        let parsedTree: AIJSONValue
        do {
            parsedTree = try JSONDecoder().decode(AIJSONValue.self, from: extractedData)
        } catch {
            throw AIProviderError.decodingFailed("JSON 语法非法：\(error.localizedDescription)")
        }

        let finalTree: AIJSONValue
        if let redactionMap, !redactionMap.isEmpty {
            finalTree = redactionMap.rehydrateJSONValue(parsedTree)
        } else {
            finalTree = parsedTree
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let finalData = try encoder.encode(finalTree)
        let finalJSONString = String(decoding: finalData, as: UTF8.self)

        let decoder = Self.makeFlexiblePayloadDecoder()
        do {
            let payload = try decoder.decode(payloadType, from: finalData)
            return (payload, finalJSONString)
        } catch {
            throw AIProviderError.decodingFailed("Schema 字段校验未通过：\(error.localizedDescription)")
        }
    }

    private static func makeFlexiblePayloadDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let raw = try? container.decode(String.self) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let isoFractional = ISO8601DateFormatter()
                isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = isoFractional.date(from: trimmed) {
                    return date
                }
                let isoStandard = ISO8601DateFormatter()
                isoStandard.formatOptions = [.withInternetDateTime]
                if let date = isoStandard.date(from: trimmed) {
                    return date
                }
                if let ymd = XlsxReader.parseDateYMD(trimmed) {
                    return ymd
                }
            }
            if let epoch = try? container.decode(Double.self), epoch.isFinite {
                return Date(timeIntervalSince1970: epoch)
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法解析日期字段"
            )
        }
        return decoder
    }

    private func buildSystemPrompt(role: AIRoleProfile, schemaDescription: String) -> String {
        var parts = [
            role.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            """
            【工作规则】
            1. 仅依据输入文书原文与只读工具返回的真实数据抽取，严禁臆造未出现的日期、案号、金额或当事人。
            2. 当文书超过 4 页或需核对既有案件/人员/审计记录时，优先调用工具（get_document_manifest / read_pages / search_in_document / lookup_workspace_entities / get_case_recent_audit）按需取数。
            3. 如文本中出现形如 [身份证_1]、[电话_1]、[银行账号_1]、[信用代码_1]、[邮箱_1] 的脱敏占位符，请原样保留该占位符，切勿改写或猜测原值。
            4. 最终回复必须仅输出单个严格合法的 JSON 对象，不要附加 ```json 围栏或多余解释。
            """,
        ]
        if let schema = schemaDescription.trimmedNonEmpty {
            parts.append("【输出 JSON Schema 约定】\n\(schema)")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func isUnsupportedReasoningEffortError(body: String) -> Bool {
        let lower = body.lowercased()
        if lower.contains("reasoning_effort") {
            return true
        }
        return lower.contains("unknown parameter")
            || lower.contains("unsupported parameter")
            || lower.contains("unrecognized")
            || lower.contains("unknown field")
            || lower.contains("extra inputs are not permitted")
    }

    private func makeRequest(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = requestTimeoutSeconds
        return request
    }

    private static func openAIModelsProbeCandidates(
        for baseURL: String
    ) -> [(modelsURL: String, resolvedBaseURL: String)] {
        let trimmed = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        let path = (URLComponents(string: trimmed)?.path ?? "").lowercased()
        let hasVersionSegment = path.hasSuffix("/v1")
            || path.hasSuffix("/v2")
            || path.hasSuffix("/v3")
            || path.hasSuffix("/v4")
            || path.contains("/v1/")
            || path.contains("/compatible-mode")
        if hasVersionSegment {
            return [("\(trimmed)/models", trimmed)]
        }
        return [
            ("\(trimmed)/v1/models", "\(trimmed)/v1"),
            ("\(trimmed)/models", trimmed),
        ]
    }

    private static func openAIChatCompletionsURL(for baseURL: String) -> String {
        let trimmed = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        let path = (URLComponents(string: trimmed)?.path ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty {
            return "\(trimmed)/v1/chat/completions"
        }
        return "\(trimmed)/chat/completions"
    }

    private static func chooseRecommendedModel(
        from models: [String],
        protocolKind: AIProviderProtocol
    ) -> String {
        guard !models.isEmpty else { return "" }
        let preferences: [String]
        switch protocolKind {
        case .ollamaNative:
            preferences = ["qwen2.5vl", "qwen3-vl", "qwen2.5-vl", "llama3.2-vision", "minicpm-v", "gemma3", "qwen2.5", "qwen3", "deepseek", "llama3"]
        case .openAICompatible:
            preferences = ["gpt-4o", "gpt-4.1", "qwen-vl", "qwen2.5-vl", "deepseek-chat", "gemini-2.5", "claude-sonnet", "qwen-plus"]
        case .anthropicMessages:
            preferences = ["claude-sonnet-4", "claude-3-7-sonnet", "claude-3-5-sonnet", "claude-haiku"]
        }
        for keyword in preferences {
            if let exact = models.first(where: { $0.lowercased() == keyword }) {
                return exact
            }
            if let fullVariant = models.first(where: {
                let lower = $0.lowercased()
                return lower.contains(keyword) && !lower.contains("mini") && !lower.contains("nano")
            }) {
                return fullVariant
            }
            if let hit = models.first(where: { $0.lowercased().contains(keyword) }) {
                return hit
            }
        }
        return models[0]
    }

    private static func inferVisionSupport(
        modelName: String,
        allModels: [String],
        protocolKind: AIProviderProtocol
    ) -> Bool {
        if protocolKind == .anthropicMessages {
            let lower = modelName.lowercased()
            return lower.isEmpty || lower.contains("claude-3") || lower.contains("claude-4") || lower.contains("sonnet") || lower.contains("opus") || lower.contains("haiku")
        }
        let target = modelName.isEmpty ? (allModels.first ?? "") : modelName
        let lower = target.lowercased()
        let visionMarkers = [
            "vl", "vision", "llava", "minicpm-v", "gemma3", "pixtral", "moondream",
            "bakllava", "gpt-4o", "gpt-4.1", "gpt-5", "claude-3", "claude-4", "gemini",
        ]
        return visionMarkers.contains { lower.contains($0) }
    }
}
