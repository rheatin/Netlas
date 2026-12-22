import SwiftUI

/// 偏好设置中的「AI 助手」页签：端点零配置自动识别、模型探测、隐私边界与多角色 AI 档案管理。
struct AISettingsView: View {
    let store: AppStore

    @State private var quickURLDraft = ""
    @State private var quickKeyDraft = ""
    @State private var apiKeyDraft = ""
    @State private var showAPIKeyPlaintext = false
    @State private var isProbing = false
    @State private var probeStatusMessage: String?
    @State private var probeStatusIsError = false

    @State private var editingRoleProfile: AIRoleProfile?
    @State private var isCreatingNewRole = false
    @State private var pendingDeleteRole: AIRoleProfile?

    private var profileStore: AIProfileStore { store.aiProfileStore }

    private var activeEndpoint: AIProviderEndpointConfig? {
        profileStore.activeEndpoint
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NetlasTheme.Space.s12) {
                quickAddEndpointCard
                endpointEditorCard
                roleProfilesCard
            }
            .padding(20)
        }
        .onAppear {
            syncAPIKeyDraft()
        }
        .onChange(of: profileStore.activeEndpointID) { _, _ in
            syncAPIKeyDraft()
            probeStatusMessage = nil
        }
        .sheet(item: $editingRoleProfile) { profile in
            AIRoleProfileEditorSheet(
                store: store,
                initialProfile: profile,
                isNew: isCreatingNewRole,
                onSave: { updated in
                    profileStore.upsertRoleProfile(updated)
                },
                onResetBuiltIn: { id in
                    profileStore.resetBuiltInRoleProfile(id: id)
                },
                onDeleteCustom: { id in
                    profileStore.deleteCustomRoleProfile(id: id)
                }
            )
        }
        .confirmationDialog(
            "删除自定义 AI 角色「\(pendingDeleteRole?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingDeleteRole != nil },
                set: { if !$0 { pendingDeleteRole = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除角色", role: .destructive) {
                if let target = pendingDeleteRole {
                    profileStore.deleteCustomRoleProfile(id: target.id)
                }
                pendingDeleteRole = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteRole = nil
            }
        } message: {
            Text("删除后历史审计日志中已记录的 AI 署名快照不受影响。")
        }
    }

    // MARK: - 1. Quick URL Paste & Auto-Detection

    private var quickAddEndpointCard: some View {
        let trimmedQuickURL = quickURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let detection = trimmedQuickURL.isEmpty
            ? nil
            : AIEndpointDetector.detect(from: trimmedQuickURL, apiKeyHint: quickKeyDraft.trimmedNonEmpty)

        return aiCard(title: "快速添加或更新 AI 服务端点", systemImage: "wand.and.stars") {
            Text("粘贴任意地址（OpenAI、Anthropic、DeepSeek、Ollama、LM Studio 或自定义代理），自动识别协议与隐私建议。")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: NetlasTheme.Space.s8) {
                TextField(
                    "https://api.openai.com、https://api.anthropic.com 或 http://localhost:11434",
                    text: $quickURLDraft
                )
                .textFieldStyle(.roundedBorder)
                .font(NetlasTheme.TypeScale.bodySmall)

                Button("添加 / 更新") {
                    let saved = profileStore.upsertEndpointFromURL(
                        trimmedQuickURL,
                        apiKey: quickKeyDraft.trimmedNonEmpty
                    )
                    quickURLDraft = ""
                    quickKeyDraft = ""
                    apiKeyDraft = profileStore.apiKey(for: saved.id) ?? ""
                    probeStatusMessage = "已保存端点「\(saved.name)」，点击下方「探测连接并拉取模型」验证连通性。"
                    probeStatusIsError = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(trimmedQuickURL.isEmpty)
            }

            if let detection {
                HStack(spacing: NetlasTheme.Space.s6) {
                    NetlasPill(
                        text: detection.vendorLabel,
                        style: .tone(NetlasTheme.Semantic.info),
                        size: .compact,
                        systemImage: "sparkles"
                    )
                    NetlasPill(
                        text: detection.protocolKind.label,
                        style: .subtle,
                        size: .compact
                    )
                    NetlasPill(
                        text: "建议：\(detection.suggestedPrivacyMode.shortBadge)",
                        style: .tone(privacyTone(for: detection.suggestedPrivacyMode)),
                        size: .compact,
                        systemImage: detection.suggestedPrivacyMode == .localOffline ? "lock.shield.fill" : "shield.lefthalf.filled"
                    )
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - 2. Active Endpoint Detail & Probe

    private var endpointEditorCard: some View {
        aiCard(title: "当前 AI 端点与模型配置", systemImage: "server.rack") {
            if !profileStore.endpoints.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        ForEach(profileStore.endpoints) { ep in
                            let isSelected = ep.id == activeEndpoint?.id
                            Button {
                                profileStore.activeEndpointID = ep.id
                            } label: {
                                HStack(spacing: NetlasTheme.Space.s4) {
                                    Circle()
                                        .fill(privacyTone(for: ep.privacyMode).foreground)
                                        .frame(width: 6, height: 6)
                                    Text(ep.name)
                                        .font(NetlasTheme.TypeScale.caption.weight(isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, NetlasTheme.Space.s8)
                                .padding(.vertical, 4)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.16) : NetlasTheme.Control.fill,
                                    in: Capsule()
                                )
                                .overlay {
                                    Capsule().strokeBorder(
                                        isSelected ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                                        lineWidth: 0.75
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if let endpoint = activeEndpoint {
                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("端点名称")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            TextField("端点显示名称", text: endpointBinding(\.name))
                                .textFieldStyle(.roundedBorder)
                                .font(NetlasTheme.TypeScale.bodySmall)
                        }
                        .frame(maxWidth: 180)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("服务地址 (Base URL)")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            TextField("https://api.openai.com/v1", text: endpointBinding(\.baseURL))
                                .textFieldStyle(.roundedBorder)
                                .font(NetlasTheme.TypeScale.bodySmall)
                        }
                    }

                    // Secure API Key (stored exclusively in AIKeychainStore)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("API Key（安全存储于 macOS 钥匙串，不写入 JSON）")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Spacer()
                            if endpoint.isLoopbackHost && apiKeyDraft.trimmedNonEmpty == nil {
                                NetlasPill(text: "本地免密钥", style: .tone(NetlasTheme.Semantic.success), size: .compact)
                            } else if profileStore.apiKey(for: endpoint.id)?.trimmedNonEmpty != nil {
                                NetlasPill(text: "已存钥匙串", style: .tone(NetlasTheme.Semantic.info), size: .compact, systemImage: "key.fill")
                            }
                        }

                        HStack(spacing: NetlasTheme.Space.s6) {
                            Group {
                                if showAPIKeyPlaintext {
                                    TextField("sk-... 或留空（本地模型无需密钥）", text: $apiKeyDraft)
                                } else {
                                    SecureField("sk-... 或留空（本地模型无需密钥）", text: $apiKeyDraft)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .onChange(of: apiKeyDraft) { _, newValue in
                                profileStore.setAPIKey(newValue.trimmedNonEmpty, for: endpoint.id)
                            }

                            Button {
                                showAPIKeyPlaintext.toggle()
                            } label: {
                                Image(systemName: showAPIKeyPlaintext ? "eye.slash" : "eye")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(NetlasTheme.Radius.sm)))
                            .help(showAPIKeyPlaintext ? "隐藏密钥" : "显示密钥")
                        }
                    }

                    // Protocol Override + Probe Button
                    HStack(spacing: NetlasTheme.Space.s8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("接口协议")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Picker("接口协议", selection: protocolBinding) {
                                ForEach(AIProviderProtocol.allCases) { proto in
                                    Text(proto.label).tag(proto)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170)
                        }

                        Spacer(minLength: NetlasTheme.Space.s4)

                        VStack(alignment: .trailing, spacing: 3) {
                            Text("连通性与模型列表")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            HStack(spacing: NetlasTheme.Space.s6) {
                                Button {
                                    runProbe(for: endpoint)
                                } label: {
                                    HStack(spacing: NetlasTheme.Space.s4) {
                                        if isProbing {
                                            ProgressView()
                                                .controlSize(.small)
                                                .scaleEffect(0.7)
                                        } else {
                                            Image(systemName: "antenna.radiowaves.left.and.right")
                                                .font(.system(size: 11, weight: .semibold))
                                        }
                                        Text(isProbing ? "正在探测…" : "探测连接并拉取模型")
                                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(isProbing || endpoint.baseURL.trimmedNonEmpty == nil)

                                if profileStore.endpoints.count > 1 {
                                    Button {
                                        profileStore.removeEndpoint(id: endpoint.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .buttonStyle(NetlasInteractiveButtonStyle(role: .destructiveGhost, shape: .circle, horizontalPadding: 5, verticalPadding: 5))
                                    .help("删除当前端点")
                                }
                            }
                        }
                    }

                    if let probeStatusMessage {
                        let tone = probeStatusIsError ? NetlasTheme.Semantic.overdue : NetlasTheme.Semantic.success
                        HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
                            Image(systemName: probeStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tone.foreground)
                                .padding(.top, 1)
                            Text(probeStatusMessage)
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(tone.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .padding(NetlasTheme.Space.s8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tone.background, in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                                .strokeBorder(tone.border, lineWidth: 0.75)
                        }
                    }

                    // Model selector (discovered models + custom model ID)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("识别模型")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Spacer()
                            if !endpoint.discoveredModels.isEmpty {
                                Text("已发现 \(endpoint.discoveredModels.count) 个模型")
                                    .font(NetlasTheme.TypeScale.captionCompact)
                                    .netlasNumeric()
                                    .foregroundStyle(NetlasTheme.Text.tertiary)
                            }
                        }

                        HStack(spacing: NetlasTheme.Space.s8) {
                            if !endpoint.discoveredModels.isEmpty {
                                Picker("已探测模型", selection: discoveredModelPickerBinding(for: endpoint)) {
                                    Text("选择已发现模型…").tag("")
                                    ForEach(endpoint.discoveredModels, id: \.self) { model in
                                        Text(model).tag(model)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: 230)
                            }

                            TextField(
                                "自定义模型 ID（如 gpt-4o-mini / claude-sonnet-4-5 / qwen2.5:14b）",
                                text: endpointBinding(\.selectedModel)
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(NetlasTheme.TypeScale.bodySmall)
                        }
                    }

                    // Vision + Privacy Mode + Reasoning Budget
                    Toggle(isOn: endpointBinding(\.supportsVision)) {
                        Text("模型支持多模态视觉（允许在隐私策略许可时直接识别截图/扫描件原图）")
                            .font(NetlasTheme.TypeScale.bodySmall)
                    }

                    HStack(spacing: NetlasTheme.Space.s12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("数据隐私边界")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Picker("数据隐私边界", selection: endpointBinding(\.privacyMode)) {
                                ForEach(AIPrivacyMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text("默认思考深度")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Picker("默认思考深度", selection: endpointBinding(\.reasoningBudget)) {
                                ForEach(AIReasoningBudget.allCases) { budget in
                                    Text(budget.label).tag(budget)
                                }
                            }
                            .labelsHidden()
                        }
                    }

                    Text(privacyDescription(for: endpoint.privacyMode))
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 3. Multi-Role AI Profiles

    private var roleProfilesCard: some View {
        @Bindable var bindableProfileStore = profileStore

        return aiCard(title: "多角色 AI 助理档案（双署名审计来源）", systemImage: "person.3.sequence.fill") {
            HStack(spacing: NetlasTheme.Space.s8) {
                Toggle("按文档类型自动匹配专职 AI 角色", isOn: $bindableProfileStore.autoRouteRoles)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                Spacer()
                Button {
                    isCreatingNewRole = true
                    editingRoleProfile = AIRoleProfile(
                        name: "自定义办案助理",
                        roleTitle: "专项文档识别",
                        avatarColorHex: "#4F6D7A",
                        systemImage: "sparkles",
                        builtInKind: nil,
                        systemPrompt: "你是律所专项文书识别助理。请仅依据输入文书原文提取核心案件字段、时间节点与财务信息，并附原文依据。不得猜测未出现的日期或主体。",
                        allowedEntityTypes: [.project, .node, .person],
                        defaultReasoningBudget: .low,
                        isEnabled: true
                    )
                } label: {
                    Label("新建 AI 角色", systemImage: "plus")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                }
                .controlSize(.small)
            }

            Text("每位 AI 角色拥有独立的系统提示词、实体写入权限与可选模型覆盖，确认入库时与人工操作人共同写入防篡改审计链。")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: NetlasTheme.Space.s6) {
                ForEach(profileStore.roleProfiles) { role in
                    roleProfileRow(role)
                }
            }
        }
    }

    private func roleProfileRow(_ role: AIRoleProfile) -> some View {
        let tint = operatorAvatarColor(hex: role.avatarColorHex)
        let overrideEndpointName = role.preferredEndpointID.flatMap { id in
            profileStore.endpoints.first(where: { $0.id == id })?.name
        }

        return HStack(alignment: .center, spacing: NetlasTheme.Space.s8) {
            ZStack {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .fill(tint.opacity(0.16))
                Image(systemName: role.systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: NetlasTheme.Space.s4) {
                    Text(role.name)
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .foregroundStyle(role.isEnabled ? NetlasTheme.Text.primary : NetlasTheme.Text.tertiary)
                    NetlasPill(
                        text: role.roleTitle,
                        style: .tinted(tint),
                        size: .compact
                    )
                    NetlasPill(
                        text: role.builtInKind != nil ? "预设" : "自定义",
                        style: .subtle,
                        size: .compact
                    )
                }

                HStack(spacing: NetlasTheme.Space.s6) {
                    Text("权限：\(role.allowedEntityTypes.map { $0.displayName() }.sorted().joined(separator: "、"))")
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let overrideEndpointName {
                        Text("· 端点：\(overrideEndpointName)")
                            .font(NetlasTheme.TypeScale.captionCompact)
                            .foregroundStyle(NetlasTheme.Text.tertiary)
                    }
                    if let modelOverride = role.preferredModelOverride.trimmedNonEmpty {
                        Text("· 模型：\(modelOverride)")
                            .font(NetlasTheme.TypeScale.captionCompact)
                            .foregroundStyle(NetlasTheme.Text.tertiary)
                    }
                }
            }

            Spacer(minLength: NetlasTheme.Space.s4)

            Toggle("", isOn: Binding(
                get: { role.isEnabled },
                set: { newVal in
                    var updated = role
                    updated.isEnabled = newVal
                    profileStore.upsertRoleProfile(updated)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)

            Button("编辑") {
                isCreatingNewRole = false
                editingRoleProfile = role
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(NetlasTheme.Radius.sm)))
            .font(NetlasTheme.TypeScale.caption)

            if role.builtInKind != nil {
                Button("恢复预设") {
                    profileStore.resetBuiltInRoleProfile(id: role.id)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(NetlasTheme.Radius.sm)))
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.secondary)
            } else {
                Button {
                    pendingDeleteRole = role
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .destructiveGhost, shape: .circle, horizontalPadding: 5, verticalPadding: 5))
                .help("删除角色")
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s6)
        .background(
            NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    // MARK: - Helpers & Bindings

    private func aiCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
            HStack(spacing: NetlasTheme.Space.s6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
            }
            content()
        }
        .padding(NetlasTheme.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surface,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    private func syncAPIKeyDraft() {
        if let id = activeEndpoint?.id {
            apiKeyDraft = profileStore.apiKey(for: id) ?? ""
        } else {
            apiKeyDraft = ""
        }
    }

    private func endpointBinding<Value>(_ keyPath: WritableKeyPath<AIProviderEndpointConfig, Value>) -> Binding<Value> {
        Binding(
            get: {
                activeEndpoint![keyPath: keyPath]
            },
            set: { newValue in
                guard var current = activeEndpoint else { return }
                current[keyPath: keyPath] = newValue
                profileStore.updateEndpoint(current)
            }
        )
    }

    private var protocolBinding: Binding<AIProviderProtocol> {
        Binding(
            get: { activeEndpoint?.protocolKind ?? .openAICompatible },
            set: { newProto in
                guard var current = activeEndpoint else { return }
                current.protocolKind = newProto
                current.isProtocolAutoDetected = false
                profileStore.updateEndpoint(current)
            }
        )
    }

    private func discoveredModelPickerBinding(for endpoint: AIProviderEndpointConfig) -> Binding<String> {
        Binding(
            get: {
                endpoint.discoveredModels.contains(endpoint.selectedModel) ? endpoint.selectedModel : ""
            },
            set: { newValue in
                guard !newValue.isEmpty, var current = activeEndpoint else { return }
                current.selectedModel = newValue
                profileStore.updateEndpoint(current)
            }
        )
    }

    private func runProbe(for endpoint: AIProviderEndpointConfig) {
        isProbing = true
        probeStatusMessage = nil
        probeStatusIsError = false
        let rawURL = endpoint.baseURL
        let key = apiKeyDraft.trimmedNonEmpty
        let endpointID = endpoint.id

        Task { @MainActor in
            let startTime = Date()
            do {
                let outcome = try await AIProviderClient().probeAndDiscover(rawURL: rawURL, apiKey: key)
                let elapsedMs = max(1, Int(Date().timeIntervalSince(startTime) * 1000))
                if var updated = profileStore.endpoints.first(where: { $0.id == endpointID }) {
                    updated.protocolKind = outcome.protocolKind
                    updated.baseURL = outcome.normalizedBaseURL
                    updated.isProtocolAutoDetected = true
                    updated.discoveredModels = outcome.models
                    if updated.selectedModel.trimmedNonEmpty == nil || (!outcome.models.isEmpty && !outcome.models.contains(updated.selectedModel)) {
                        updated.selectedModel = outcome.recommendedModel
                    }
                    updated.supportsVision = outcome.supportsVision
                    updated.supportsStructuredOutputs = outcome.supportsStructuredOutputs
                    if !updated.isLoopbackHost && updated.privacyMode == .localOffline {
                        updated.privacyMode = outcome.suggestedPrivacyMode
                    }
                    profileStore.updateEndpoint(updated)
                }
                probeStatusMessage = "探测成功 · 延迟 \(elapsedMs)ms · 发现 \(outcome.models.count) 个模型 · 协议：\(outcome.protocolKind.label)"
                probeStatusIsError = false
            } catch {
                probeStatusMessage = error.localizedDescription
                probeStatusIsError = true
            }
            isProbing = false
        }
    }

    private func privacyTone(for mode: AIPrivacyMode) -> NetlasTone {
        switch mode {
        case .localOffline: return NetlasTheme.Semantic.success
        case .cloudRedactedPII: return NetlasTheme.Semantic.info
        case .cloudRawTextOnly, .cloudFullMultimodal: return NetlasTheme.Semantic.warning
        }
    }

    private func privacyDescription(for mode: AIPrivacyMode) -> String {
        switch mode {
        case .localOffline:
            return "数据仅在本地回环服务（如 Ollama / LM Studio）处理，绝不离开本机。"
        case .cloudRedactedPII:
            return "发送前在本地自动将身份证号、手机号、银行卡号、统一社会信用代码替换为脱敏占位符，响应返回后在本地无损回填；不上传原图。"
        case .cloudRawTextOnly:
            return "仅上传本地 OCR/文本解析后的文字内容，不上传截图或扫描件图像像素。"
        case .cloudFullMultimodal:
            return "向云端模型发送压缩后的关键页图像与原文，适合复杂印章、排版表格与低清扫描件。"
        }
    }
}

// MARK: - Role Profile Editor Sheet

private struct AIRoleProfileEditorSheet: View {
    let store: AppStore
    let isNew: Bool
    let onSave: (AIRoleProfile) -> Void
    let onResetBuiltIn: (UUID) -> Void
    let onDeleteCustom: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draft: AIRoleProfile

    private static let colorPalette: [String] = [
        "#3B6EA5", "#B85D3B", "#2E7D6B", "#7A5EA7",
        "#C27D2C", "#4F6D7A", "#9B4D6F", "#4B7F52",
    ]

    private static let iconChoices: [String] = [
        "sparkles", "doc.text.magnifyingglass", "exclamationmark.shield.fill",
        "yensign.circle.fill", "bubble.left.and.text.bubble.right.fill",
        "scale.3d", "building.columns.fill", "briefcase.fill",
        "checklist", "magnifyingglass.circle.fill",
    ]

    init(
        store: AppStore,
        initialProfile: AIRoleProfile,
        isNew: Bool,
        onSave: @escaping (AIRoleProfile) -> Void,
        onResetBuiltIn: @escaping (UUID) -> Void,
        onDeleteCustom: @escaping (UUID) -> Void
    ) {
        self.store = store
        self.isNew = isNew
        self.onSave = onSave
        self.onResetBuiltIn = onResetBuiltIn
        self.onDeleteCustom = onDeleteCustom
        _draft = State(initialValue: initialProfile)
    }

    var body: some View {
        let tint = operatorAvatarColor(hex: draft.avatarColorHex)

        ModalSheetChrome(footerVerticalPadding: 11) {
            HStack(spacing: NetlasTheme.Space.s8) {
                ZStack {
                    RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                        .fill(tint.opacity(0.18))
                    Image(systemName: draft.systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(isNew ? "新建 AI 角色" : "编辑 AI 角色")
                        .font(NetlasTheme.TypeScale.title)
                    Text(draft.builtInKind != nil ? "内置专职角色（可自定义提示词与模型覆盖，随时可恢复预设）" : "自定义专职 AI 助理")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                Spacer()
            }
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s12) {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("角色名称")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            TextField("如：案卷录入助手", text: $draft.name)
                                .textFieldStyle(.roundedBorder)
                                .font(NetlasTheme.TypeScale.bodySmall)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text("职责头衔")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            TextField("如：立案与主体建档", text: $draft.roleTitle)
                                .textFieldStyle(.roundedBorder)
                                .font(NetlasTheme.TypeScale.bodySmall)
                        }
                    }

                    // Color Palette & SF Symbol Icon Picker
                    HStack(alignment: .top, spacing: NetlasTheme.Space.s16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("角色标识色")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            HStack(spacing: 6) {
                                ForEach(Self.colorPalette, id: \.self) { hex in
                                    let isSelected = draft.avatarColorHex.caseInsensitiveCompare(hex) == .orderedSame
                                    Button {
                                        draft.avatarColorHex = hex
                                    } label: {
                                        Circle()
                                            .fill(operatorAvatarColor(hex: hex))
                                            .frame(width: 20, height: 20)
                                            .overlay {
                                                if isSelected {
                                                    Circle().strokeBorder(.white, lineWidth: 2)
                                                }
                                            }
                                            .overlay {
                                                if isSelected {
                                                    Circle().strokeBorder(operatorAvatarColor(hex: hex), lineWidth: 1).padding(-2)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Spacer(minLength: 0)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("角色图标")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        HStack(spacing: 6) {
                            ForEach(Self.iconChoices, id: \.self) { symbol in
                                let isSelected = draft.systemImage == symbol
                                Button {
                                    draft.systemImage = symbol
                                } label: {
                                    Image(systemName: symbol)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(isSelected ? tint : NetlasTheme.Text.secondary)
                                        .frame(width: 28, height: 28)
                                        .background(
                                            isSelected ? tint.opacity(0.18) : NetlasTheme.Control.fill,
                                            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                                        )
                                        .overlay {
                                            RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                                                .strokeBorder(isSelected ? tint : NetlasTheme.Stroke.subtle, lineWidth: isSelected ? 1 : 0.75)
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // System Prompt
                    VStack(alignment: .leading, spacing: 4) {
                        Text("系统提示词 (System Prompt)")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        TextEditor(text: $draft.systemPrompt)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .frame(minHeight: 110, maxHeight: 150)
                            .padding(6)
                            .background(
                                NetlasTheme.Surface.input,
                                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                                    .strokeBorder(NetlasTheme.Stroke.standard, lineWidth: 0.75)
                            }
                    }

                    // Allowed AuditEntityType toggles
                    VStack(alignment: .leading, spacing: 6) {
                        Text("允许提议变更的实体范围")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                            alignment: .leading,
                            spacing: 6
                        ) {
                            ForEach(AuditEntityType.allCases, id: \.self) { entityType in
                                Toggle(
                                    entityType.displayName(vocabulary: store.vocabulary),
                                    isOn: Binding(
                                        get: { draft.allowedEntityTypes.contains(entityType) },
                                        set: { isOn in
                                            if isOn {
                                                draft.allowedEntityTypes.insert(entityType)
                                            } else {
                                                draft.allowedEntityTypes.remove(entityType)
                                            }
                                        }
                                    )
                                )
                                .font(NetlasTheme.TypeScale.caption)
                                .toggleStyle(.checkbox)
                            }
                        }
                    }

                    // Endpoint & Model Overrides
                    HStack(spacing: NetlasTheme.Space.s8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("专属端点覆盖（可选）")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Picker("专属端点覆盖", selection: $draft.preferredEndpointID) {
                                Text("跟随默认端点").tag(Optional<UUID>.none)
                                ForEach(store.aiProfileStore.endpoints) { ep in
                                    Text(ep.name).tag(Optional(ep.id))
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text("专属模型 ID 覆盖（可选）")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            TextField(
                                "留空则使用端点默认模型",
                                text: Binding(
                                    get: { draft.preferredModelOverride ?? "" },
                                    set: { draft.preferredModelOverride = $0.trimmedNonEmpty }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(NetlasTheme.TypeScale.bodySmall)
                        }
                    }

                    HStack(spacing: NetlasTheme.Space.s12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("角色思考预算")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Picker("角色思考预算", selection: $draft.defaultReasoningBudget) {
                                ForEach(AIReasoningBudget.allCases) { b in
                                    Text(b.label).tag(b)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 180)
                        }

                        Spacer()

                        Toggle("启用该角色", isOn: $draft.isEnabled)
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
                .padding(20)
            }
        } footer: {
            HStack {
                if !isNew {
                    if draft.builtInKind != nil {
                        Button("恢复预设") {
                            onResetBuiltIn(draft.id)
                            dismiss()
                        }
                        .controlSize(.small)
                    } else {
                        Button("删除角色", role: .destructive) {
                            onDeleteCustom(draft.id)
                            dismiss()
                        }
                        .controlSize(.small)
                    }
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存角色") {
                    onSave(draft)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 540, height: 590)
        .background(WarmCanvasBackground())
    }
}
