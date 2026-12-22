import Foundation
import Observation

/// 持久化于 `ai-profiles.json` 的 AI 端点与多角色配置快照（不含任何 API Key 明文）。
struct AIProfileConfiguration: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var endpoints: [AIProviderEndpointConfig]
    var activeEndpointID: UUID?
    var roleProfiles: [AIRoleProfile]
    var selectedRoleID: UUID?
    var autoRouteRoles: Bool

    static let currentSchemaVersion = 1

    init(
        schemaVersion: Int = currentSchemaVersion,
        endpoints: [AIProviderEndpointConfig],
        activeEndpointID: UUID?,
        roleProfiles: [AIRoleProfile],
        selectedRoleID: UUID?,
        autoRouteRoles: Bool
    ) {
        self.schemaVersion = schemaVersion
        self.endpoints = endpoints
        self.activeEndpointID = activeEndpointID
        self.roleProfiles = roleProfiles
        self.selectedRoleID = selectedRoleID
        self.autoRouteRoles = autoRouteRoles
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, endpoints, activeEndpointID, roleProfiles, selectedRoleID, autoRouteRoles
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        self.endpoints = (try? container.decodeIfPresent([AIProviderEndpointConfig].self, forKey: .endpoints)) ?? []
        self.activeEndpointID = try? container.decodeIfPresent(UUID.self, forKey: .activeEndpointID)
        self.roleProfiles = (try? container.decodeIfPresent([AIRoleProfile].self, forKey: .roleProfiles)) ?? []
        self.selectedRoleID = try? container.decodeIfPresent(UUID.self, forKey: .selectedRoleID)
        self.autoRouteRoles = (try? container.decodeIfPresent(Bool.self, forKey: .autoRouteRoles)) ?? true
    }
}

/// 本地 AI 服务端点与多角色档案持久化存储。
@MainActor
@Observable
final class AIProfileStore {
    static let defaultOllamaEndpointID = UUID(uuidString: "E1000000-0000-4000-8000-000000000001")!

    private(set) var endpoints: [AIProviderEndpointConfig]
    var activeEndpointID: UUID? {
        didSet {
            guard isInitialized, activeEndpointID != oldValue else { return }
            persist()
        }
    }
    private(set) var roleProfiles: [AIRoleProfile]
    var selectedRoleID: UUID? {
        didSet {
            guard isInitialized, selectedRoleID != oldValue else { return }
            persist()
        }
    }
    var autoRouteRoles: Bool {
        didSet {
            guard isInitialized, autoRouteRoles != oldValue else { return }
            persist()
        }
    }

    @ObservationIgnored let fileURL: URL?
    @ObservationIgnored let keychainStore: AIKeychainStore
    @ObservationIgnored private var isInitialized = false

    var activeEndpoint: AIProviderEndpointConfig? {
        if let activeEndpointID,
           let matched = endpoints.first(where: { $0.id == activeEndpointID }) {
            return matched
        }
        return endpoints.first
    }

    var selectedRoleProfile: AIRoleProfile {
        if let selectedRoleID,
           let matched = roleProfiles.first(where: { $0.id == selectedRoleID }) {
            return matched
        }
        if let firstEnabled = roleProfiles.first(where: \.isEnabled) {
            return firstEnabled
        }
        return roleProfiles.first ?? AIRoleProfile.builtInPresets[0]
    }

    init(
        fileURL: URL? = nil,
        keychainStore: AIKeychainStore? = nil,
        inMemoryOnly: Bool = false
    ) {
        let resolvedURL: URL?
        if inMemoryOnly {
            resolvedURL = nil
        } else if let fileURL {
            resolvedURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            resolvedURL = base.appendingPathComponent("Netlas/ai-profiles.json", conformingTo: .json)
        }
        self.fileURL = resolvedURL
        self.keychainStore = keychainStore ?? AIKeychainStore(inMemory: inMemoryOnly)

        let loaded = resolvedURL.flatMap { Self.loadConfiguration(from: $0) }

        var initialEndpoints = loaded?.endpoints ?? []
        if initialEndpoints.isEmpty {
            initialEndpoints = [Self.makeDefaultOllamaEndpoint()]
        }
        self.endpoints = initialEndpoints

        if let savedActive = loaded?.activeEndpointID,
           initialEndpoints.contains(where: { $0.id == savedActive }) {
            self.activeEndpointID = savedActive
        } else {
            self.activeEndpointID = initialEndpoints.first?.id
        }

        let mergedRoles = Self.mergeBuiltInPresets(with: loaded?.roleProfiles ?? [])
        self.roleProfiles = mergedRoles

        if let savedRole = loaded?.selectedRoleID,
           mergedRoles.contains(where: { $0.id == savedRole }) {
            self.selectedRoleID = savedRole
        } else {
            self.selectedRoleID = AIRoleBuiltInKind.caseIntake.fixedProfileID
        }

        self.autoRouteRoles = loaded?.autoRouteRoles ?? true
        self.isInitialized = true

        if loaded == nil {
            persist()
        }
    }

    // MARK: - Endpoint Management

    @discardableResult
    func upsertEndpointFromURL(
        _ rawURL: String,
        name: String? = nil,
        apiKey: String? = nil
    ) -> AIProviderEndpointConfig {
        let detection = AIEndpointDetector.detect(from: rawURL, apiKeyHint: apiKey)
        let normalizedKey = detection.normalizedBaseURL.lowercased()
        let cleanedName = name.trimmedNonEmpty

        let savedConfig: AIProviderEndpointConfig
        if let existingIdx = endpoints.firstIndex(where: {
            $0.baseURL.lowercased() == normalizedKey
        }) {
            var updated = endpoints[existingIdx]
            updated.baseURL = detection.normalizedBaseURL
            updated.protocolKind = detection.protocolKind
            updated.isProtocolAutoDetected = true
            if let cleanedName {
                updated.name = cleanedName
            }
            if !updated.isLoopbackHost && updated.privacyMode == .localOffline {
                updated.privacyMode = detection.suggestedPrivacyMode
            }
            endpoints[existingIdx] = updated
            savedConfig = updated
        } else {
            let created = AIProviderEndpointConfig(
                name: cleanedName ?? detection.vendorLabel,
                baseURL: detection.normalizedBaseURL,
                protocolKind: detection.protocolKind,
                isProtocolAutoDetected: true,
                selectedModel: "",
                discoveredModels: [],
                supportsVision: false,
                supportsStructuredOutputs: true,
                privacyMode: detection.suggestedPrivacyMode,
                reasoningBudget: .none
            )
            endpoints.append(created)
            savedConfig = created
        }

        if let apiKey {
            keychainStore.saveKey(apiKey, for: savedConfig.id)
        }
        activeEndpointID = savedConfig.id
        persist()
        return savedConfig
    }

    func updateEndpoint(_ config: AIProviderEndpointConfig) {
        var normalized = config
        normalized.baseURL = AIProviderEndpointConfig.normalizeBaseURL(
            config.baseURL,
            for: config.protocolKind
        )
        normalized.name = config.name.trimmedNonEmpty ?? "自定义 AI 端点"

        if let idx = endpoints.firstIndex(where: { $0.id == normalized.id }) {
            endpoints[idx] = normalized
        } else {
            endpoints.append(normalized)
        }
        if activeEndpointID == nil || !endpoints.contains(where: { $0.id == activeEndpointID }) {
            activeEndpointID = normalized.id
        }
        persist()
    }

    func removeEndpoint(id: UUID) {
        endpoints.removeAll { $0.id == id }
        keychainStore.deleteKey(for: id)

        for idx in roleProfiles.indices where roleProfiles[idx].preferredEndpointID == id {
            roleProfiles[idx].preferredEndpointID = nil
        }
        if activeEndpointID == id {
            activeEndpointID = endpoints.first?.id
        }
        persist()
    }

    func apiKey(for endpointID: UUID) -> String? {
        keychainStore.readKey(for: endpointID)
    }

    func setAPIKey(_ key: String?, for endpointID: UUID) {
        keychainStore.saveKey(key, for: endpointID)
    }

    // MARK: - Role Profile Management

    func upsertRoleProfile(_ profile: AIRoleProfile) {
        var sanitized = profile
        sanitized.name = profile.name.trimmedNonEmpty ?? "自定义 AI 助理"
        sanitized.roleTitle = profile.roleTitle.trimmedNonEmpty ?? "智能识别助理"

        if let idx = roleProfiles.firstIndex(where: { $0.id == sanitized.id }) {
            if let preservedBuiltIn = roleProfiles[idx].builtInKind {
                sanitized.builtInKind = preservedBuiltIn
            } else {
                sanitized.builtInKind = nil
            }
            roleProfiles[idx] = sanitized
        } else {
            sanitized.builtInKind = nil
            roleProfiles.append(sanitized)
        }
        persist()
    }

    @discardableResult
    func deleteCustomRoleProfile(id: UUID) -> Bool {
        guard let idx = roleProfiles.firstIndex(where: { $0.id == id }) else {
            return false
        }
        guard roleProfiles[idx].builtInKind == nil else {
            return false
        }
        roleProfiles.remove(at: idx)
        if selectedRoleID == id {
            selectedRoleID = AIRoleBuiltInKind.caseIntake.fixedProfileID
        }
        persist()
        return true
    }

    @discardableResult
    func resetBuiltInRoleProfile(id: UUID) -> Bool {
        guard let idx = roleProfiles.firstIndex(where: { $0.id == id }),
              let builtInKind = roleProfiles[idx].builtInKind,
              let preset = AIRoleProfile.builtInPresets.first(where: { $0.builtInKind == builtInKind }) else {
            return false
        }
        roleProfiles[idx] = preset
        persist()
        return true
    }

    // MARK: - Resolution & Routing

    func resolvedEndpoint(for role: AIRoleProfile?) -> AIProviderEndpointConfig? {
        if let preferredID = role?.preferredEndpointID,
           let matched = endpoints.first(where: { $0.id == preferredID }) {
            return matched
        }
        return activeEndpoint
    }

    func roleProfile(for documentKind: AIDocumentKind) -> AIRoleProfile {
        if !autoRouteRoles {
            return selectedRoleProfile
        }
        let recommendedKind = AIRoleProfile.recommendedRole(for: documentKind)
        if let enabledMatch = roleProfiles.first(where: {
            $0.builtInKind == recommendedKind && $0.isEnabled
        }) {
            return enabledMatch
        }
        let fallbackSelected = selectedRoleProfile
        if fallbackSelected.isEnabled {
            return fallbackSelected
        }
        if let anyMatch = roleProfiles.first(where: { $0.builtInKind == recommendedKind }) {
            return anyMatch
        }
        return fallbackSelected
    }

    // MARK: - Persistence & Seeding Helpers

    private func persist() {
        guard let fileURL else { return }
        let snapshot = AIProfileConfiguration(
            schemaVersion: AIProfileConfiguration.currentSchemaVersion,
            endpoints: endpoints,
            activeEndpointID: activeEndpointID,
            roleProfiles: roleProfiles,
            selectedRoleID: selectedRoleID,
            autoRouteRoles: autoRouteRoles
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: [.atomic])
    }

    private static func loadConfiguration(from url: URL) -> AIProfileConfiguration? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AIProfileConfiguration.self, from: data)
    }

    private static func makeDefaultOllamaEndpoint() -> AIProviderEndpointConfig {
        AIProviderEndpointConfig(
            id: defaultOllamaEndpointID,
            name: "Ollama 本地模型",
            baseURL: "http://localhost:11434",
            protocolKind: .ollamaNative,
            isProtocolAutoDetected: true,
            selectedModel: "",
            discoveredModels: [],
            supportsVision: false,
            supportsStructuredOutputs: true,
            privacyMode: .localOffline,
            reasoningBudget: .none
        )
    }

    private static func mergeBuiltInPresets(with loaded: [AIRoleProfile]) -> [AIRoleProfile] {
        var result: [AIRoleProfile] = []
        var consumedIDs: Set<UUID> = []

        for preset in AIRoleProfile.builtInPresets {
            if let existing = loaded.first(where: {
                $0.id == preset.id || ($0.builtInKind != nil && $0.builtInKind == preset.builtInKind)
            }) {
                var preserved = existing
                preserved.id = preset.id
                preserved.builtInKind = preset.builtInKind
                result.append(preserved)
                consumedIDs.insert(existing.id)
                consumedIDs.insert(preset.id)
            } else {
                result.append(preset)
                consumedIDs.insert(preset.id)
            }
        }

        for item in loaded where !consumedIDs.contains(item.id) && item.builtInKind == nil {
            result.append(item)
            consumedIDs.insert(item.id)
        }
        return result
    }
}
