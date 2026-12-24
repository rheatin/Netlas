import SwiftUI

struct AISettingsView: View {
    private enum FieldFocus: Hashable {
        case quickURL
        case quickKey
        case endpointName
        case endpointURL
        case apiKey
        case customModel
    }

    let store: AppStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var showAddEndpointBar = false
    @State private var quickURLDraft = ""
    @State private var quickKeyDraft = ""
    @State private var apiKeyDraft = ""
    @State private var showAPIKeyPlaintext = false
    @State private var isProbing = false
    @State private var probeStatusMessage: String?
    @State private var probeStatusIsError = false
    @FocusState private var focusedField: FieldFocus?

    @State private var editingRoleProfile: AIRoleProfile?
    @State private var isCreatingNewRole = false
    @State private var pendingDeleteRole: AIRoleProfile?

    private var profileStore: AIProfileStore { store.aiProfileStore }

    private var activeEndpoint: AIProviderEndpointConfig? {
        profileStore.activeEndpoint
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                endpointSection
                roleGallerySection
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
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

    // MARK: - Unified Endpoint Section

    private var endpointSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: NetlasTheme.Space.s8) {
                Text("AI 服务端点")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .padding(.leading, 4)

                Spacer()

                Button {
                    withAnimation(NetlasTheme.Motion.snap) {
                        showAddEndpointBar.toggle()
                    }
                    if showAddEndpointBar {
                        focusedField = .quickURL
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showAddEndpointBar ? "xmark" : "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text(showAddEndpointBar ? "收起" : "新增端点")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: showAddEndpointBar ? .ghost : .accent,
                    shape: .capsule,
                    horizontalPadding: 10,
                    verticalPadding: 4
                ))
            }

            if !profileStore.endpoints.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(profileStore.endpoints) { ep in
                            let isSelected = ep.id == activeEndpoint?.id
                            Button {
                                profileStore.activeEndpointID = ep.id
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(privacyTone(for: ep.privacyMode).foreground)
                                        .frame(width: 6, height: 6)
                                    Text(ep.name)
                                        .font(NetlasTheme.TypeScale.caption.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? Color.accentColor : NetlasTheme.Text.primary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected
                                        ? Color.accentColor.opacity(0.14)
                                        : NetlasTheme.Surface.surfaceRaised.opacity(colorScheme == .dark ? 0.68 : 0.82),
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
                    .padding(.vertical, 1)
                }
            }

            if showAddEndpointBar {
                inlineAddEndpointCard
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let endpoint = activeEndpoint {
                NetlasSettingsGroupCard {
                    endpointNameAndURLRow(endpoint)
                    rowDivider
                    endpointProtocolRow
                    rowDivider
                    endpointAPIKeyRow(endpoint)
                    rowDivider
                    endpointModelAndProbeRow(endpoint)
                    rowDivider
                    endpointVisionRow(endpoint)
                    rowDivider
                    endpointPrivacyGridRow(endpoint)
                    rowDivider
                    endpointReasoningRow(endpoint)
                }
            }
        }
    }

    private var inlineAddEndpointCard: some View {
        let trimmedQuickURL = quickURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let detection = trimmedQuickURL.isEmpty
            ? nil
            : AIEndpointDetector.detect(from: trimmedQuickURL, apiKeyHint: quickKeyDraft.trimmedNonEmpty)

        return NetlasSettingsGroupCard(contentPadding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    NetlasSettingsInputBox(isFocused: focusedField == .quickURL) {
                        TextField(
                            "粘贴 OpenAI / Claude / DeepSeek / Ollama 链接…",
                            text: $quickURLDraft
                        )
                        .textFieldStyle(.plain)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .focused($focusedField, equals: .quickURL)
                    }

                    Button("保存并自动探测") {
                        let saved = profileStore.upsertEndpointFromURL(
                            trimmedQuickURL,
                            apiKey: quickKeyDraft.trimmedNonEmpty
                        )
                        quickURLDraft = ""
                        quickKeyDraft = ""
                        apiKeyDraft = profileStore.apiKey(for: saved.id) ?? ""
                        withAnimation(NetlasTheme.Motion.snap) {
                            showAddEndpointBar = false
                        }
                        runProbe(for: saved)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(trimmedQuickURL.isEmpty)
                }

                NetlasSettingsInputBox(isFocused: focusedField == .quickKey) {
                    SecureField("可选 API Key（本机 Ollama 可留空）", text: $quickKeyDraft)
                        .textFieldStyle(.plain)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .focused($focusedField, equals: .quickKey)
                }

                if let detection {
                    HStack(spacing: 6) {
                        NetlasPill(
                            text: detection.vendorLabel,
                            style: .tone(NetlasTheme.Semantic.info),
                            size: .compact,
                            systemImage: "sparkles"
                        )
                        NetlasPill(
                            text: shortProtocolTitle(detection.protocolKind),
                            style: .subtle,
                            size: .compact
                        )
                        NetlasPill(
                            text: "建议：\(detection.suggestedPrivacyMode.shortBadge)",
                            style: .tone(privacyTone(for: detection.suggestedPrivacyMode)),
                            size: .compact,
                            systemImage: detection.suggestedPrivacyMode == .localOffline
                                ? "lock.shield.fill"
                                : "shield.lefthalf.filled"
                        )
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func endpointNameAndURLRow(_ endpoint: AIProviderEndpointConfig) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("端点名称")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                NetlasSettingsInputBox(isFocused: focusedField == .endpointName) {
                    TextField("显示名称", text: endpointBinding(\.name, fallback: endpoint))
                        .textFieldStyle(.plain)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .focused($focusedField, equals: .endpointName)
                }
            }
            .frame(width: 158)

            VStack(alignment: .leading, spacing: 4) {
                Text("服务地址 (Base URL)")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                NetlasSettingsInputBox(isFocused: focusedField == .endpointURL) {
                    TextField("https://api.openai.com/v1", text: endpointBinding(\.baseURL, fallback: endpoint))
                        .textFieldStyle(.plain)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .focused($focusedField, equals: .endpointURL)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var endpointProtocolRow: some View {
        HStack(spacing: 12) {
            Text("协议类型")
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.primary)

            Spacer(minLength: 8)

            CapsuleSegmentedPicker(
                items: AIProviderProtocol.allCases.map {
                    .init(value: $0, title: shortProtocolTitle($0))
                },
                selection: protocolBinding
            )
            .padding(2)
            .background(NetlasTheme.Control.fill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func endpointAPIKeyRow(_ endpoint: AIProviderEndpointConfig) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("API Key")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)

                if endpoint.isLoopbackHost && apiKeyDraft.trimmedNonEmpty == nil {
                    NetlasPill(text: "本机服务通常无需密钥", style: .tone(NetlasTheme.Semantic.success), size: .compact)
                } else if profileStore.apiKey(for: endpoint.id)?.trimmedNonEmpty != nil {
                    NetlasPill(text: "已存钥匙串", style: .tone(NetlasTheme.Semantic.info), size: .compact, systemImage: "key.fill")
                } else {
                    Text("安全保存于 macOS 钥匙串")
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                }

                Spacer()
            }

            HStack(spacing: 6) {
                NetlasSettingsInputBox(isFocused: focusedField == .apiKey) {
                    Group {
                        if showAPIKeyPlaintext {
                            TextField(
                                endpoint.isLoopbackHost ? "留空即可（本地回环服务免密钥）" : "sk-...",
                                text: $apiKeyDraft
                            )
                        } else {
                            SecureField(
                                endpoint.isLoopbackHost ? "留空即可（本地回环服务免密钥）" : "sk-...",
                                text: $apiKeyDraft
                            )
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.bodySmall)
                    .focused($focusedField, equals: .apiKey)
                    .onChange(of: apiKeyDraft) { _, newValue in
                        profileStore.setAPIKey(newValue.trimmedNonEmpty, for: endpoint.id)
                    }
                }

                Button {
                    showAPIKeyPlaintext.toggle()
                } label: {
                    Image(systemName: showAPIKeyPlaintext ? "eye.slash" : "eye")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8), horizontalPadding: 6, verticalPadding: 5))
                .help(showAPIKeyPlaintext ? "隐藏密钥" : "显示密钥")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func endpointModelAndProbeRow(_ endpoint: AIProviderEndpointConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("模型与连通性")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)

                if !endpoint.discoveredModels.isEmpty {
                    NetlasPill(
                        text: "已发现 \(endpoint.discoveredModels.count) 个模型",
                        style: .subtle,
                        size: .compact,
                        numeric: true
                    )
                }

                Spacer()

                Button {
                    runProbe(for: endpoint)
                } label: {
                    HStack(spacing: 5) {
                        if isProbing {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.65)
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(isProbing ? "正在探测…" : "探测模型")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .accent, shape: .capsule, horizontalPadding: 10, verticalPadding: 4))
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

            HStack(spacing: 8) {
                if !endpoint.discoveredModels.isEmpty {
                    Picker("已探测模型", selection: discoveredModelPickerBinding(for: endpoint)) {
                        Text("选择已发现模型…").tag("")
                        ForEach(endpoint.discoveredModels, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 190)
                }

                NetlasSettingsInputBox(isFocused: focusedField == .customModel) {
                    TextField(
                        "模型 ID（如 gpt-4o-mini / claude-sonnet-4-5 / qwen2.5:14b）",
                        text: endpointBinding(\.selectedModel, fallback: endpoint)
                    )
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.bodySmall)
                    .focused($focusedField, equals: .customModel)
                }
            }

            if let probeStatusMessage {
                let tone = probeStatusIsError ? NetlasTheme.Semantic.overdue : NetlasTheme.Semantic.success
                HStack(alignment: .top, spacing: 6) {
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
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tone.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tone.border, lineWidth: 0.75)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func endpointVisionRow(_ endpoint: AIProviderEndpointConfig) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("视觉多模态")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
                Text("允许在隐私策略许可时直接识别截图、印章与扫描件原图")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: endpointBinding(\.supportsVision, fallback: endpoint))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func endpointPrivacyGridRow(_ endpoint: AIProviderEndpointConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("隐私边界")
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.primary)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                ],
                spacing: 8
            ) {
                ForEach(AIPrivacyMode.allCases) { mode in
                    privacyOptionTile(mode: mode, isSelected: endpoint.privacyMode == mode) {
                        var updated = endpoint
                        updated.privacyMode = mode
                        profileStore.updateEndpoint(updated)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func privacyOptionTile(
        mode: AIPrivacyMode,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let tone = privacyTone(for: mode)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: privacyIcon(for: mode))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? tone.foreground : NetlasTheme.Text.secondary)
                    .frame(width: 18, height: 18)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(privacyTileTitle(for: mode))
                            .font(NetlasTheme.TypeScale.bodySmallSemibold)
                            .foregroundStyle(isSelected ? tone.foreground : NetlasTheme.Text.primary)
                        Spacer(minLength: 0)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tone.foreground)
                        }
                    }
                    Text(privacyTileSummary(for: mode))
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? tone.background : NetlasTheme.Surface.surfaceSubtle.opacity(0.65),
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    isSelected ? tone.border : NetlasTheme.Stroke.subtle,
                    lineWidth: isSelected ? 1.25 : 0.75
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private func endpointReasoningRow(_ endpoint: AIProviderEndpointConfig) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("思考深度")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
                Text("简单台账建议极速关闭，复杂交叉核销可选轻量或标准推理")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }

            Spacer(minLength: 8)

            CapsuleSegmentedPicker(
                items: AIReasoningBudget.allCases.map {
                    .init(value: $0, title: shortReasoningTitle($0))
                },
                selection: endpointBinding(\.reasoningBudget, fallback: endpoint)
            )
            .padding(2)
            .background(NetlasTheme.Control.fill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Multi-Role Gallery Section

    private var roleGallerySection: some View {
        @Bindable var bindableProfileStore = profileStore

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: NetlasTheme.Space.s8) {
                Text("AI 专职角色")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .padding(.leading, 4)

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
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("新建角色")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .capsule, horizontalPadding: 10, verticalPadding: 4))
            }

            NetlasSettingsGroupCard {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("按文档类型自动匹配角色")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        Text("自动根据文书类型分派最合适的专职助理，确认入库时与人工操作人双署名写入审计链。")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $bindableProfileStore.autoRouteRoles)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                ],
                spacing: 10
            ) {
                ForEach(profileStore.roleProfiles) { role in
                    roleGalleryTile(role)
                }
            }
        }
    }

    private func roleGalleryTile(_ role: AIRoleProfile) -> some View {
        let tint = operatorAvatarColor(hex: role.avatarColorHex)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let scopeLabels = role.allowedEntityTypes
            .map { $0.displayName(vocabulary: store.vocabulary) }
            .sorted()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 9) {
                NetlasSettingsIconBadge(
                    systemImage: role.systemImage,
                    tint: tint,
                    size: 28,
                    cornerRadius: 7,
                    symbolSize: 13
                )

                VStack(alignment: .leading, spacing: 1) {
                    Text(role.name)
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .foregroundStyle(role.isEnabled ? NetlasTheme.Text.primary : NetlasTheme.Text.tertiary)
                        .lineLimit(1)
                    Text(role.roleTitle)
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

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
                .controlSize(.mini)
            }

            HStack(spacing: 4) {
                ForEach(Array(scopeLabels.prefix(4)), id: \.self) { label in
                    NetlasPill(text: label, style: .subtle, size: .compact)
                }
                if scopeLabels.count > 4 {
                    NetlasPill(text: "+\(scopeLabels.count - 4)", style: .subtle, size: .compact, numeric: true)
                }
            }

            Divider().opacity(0.4)

            HStack(spacing: 6) {
                Text(role.builtInKind != nil ? "内置预设" : "自定义角色")
                    .font(NetlasTheme.TypeScale.captionCompactRegular)
                    .foregroundStyle(NetlasTheme.Text.tertiary)

                if let modelOverride = role.preferredModelOverride.trimmedNonEmpty {
                    Text("· \(modelOverride)")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                if role.builtInKind == nil {
                    Button {
                        pendingDeleteRole = role
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .destructiveGhost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                    .help("删除自定义角色")
                }

                Button("编辑") {
                    isCreatingNewRole = false
                    editingRoleProfile = role
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .capsule, horizontalPadding: 9, verticalPadding: 3))
                .font(NetlasTheme.TypeScale.caption)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surfaceRaised.opacity(colorScheme == .dark ? 0.68 : 0.82),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.14 : 0.80),
                        NetlasTheme.Stroke.subtle,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        }
        .opacity(role.isEnabled ? 1.0 : 0.72)
    }

    private var rowDivider: some View {
        Divider()
            .opacity(0.45)
            .padding(.leading, 14)
    }

    // MARK: - Helpers & Bindings

    private func syncAPIKeyDraft() {
        if let id = activeEndpoint?.id {
            apiKeyDraft = profileStore.apiKey(for: id) ?? ""
        } else {
            apiKeyDraft = ""
        }
    }

    private func endpointBinding<Value>(
        _ keyPath: WritableKeyPath<AIProviderEndpointConfig, Value>,
        fallback: AIProviderEndpointConfig
    ) -> Binding<Value> {
        Binding(
            get: {
                (activeEndpoint ?? fallback)[keyPath: keyPath]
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
        let key = profileStore.apiKey(for: endpoint.id)?.trimmedNonEmpty ?? apiKeyDraft.trimmedNonEmpty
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
                probeStatusMessage = "连接正常 · 发现 \(outcome.models.count) 个模型 · \(elapsedMs)ms · \(shortProtocolTitle(outcome.protocolKind))"
                probeStatusIsError = false
            } catch {
                probeStatusMessage = error.localizedDescription
                probeStatusIsError = true
            }
            isProbing = false
        }
    }

    private func shortProtocolTitle(_ proto: AIProviderProtocol) -> String {
        switch proto {
        case .openAICompatible: return "OpenAI 兼容"
        case .anthropicMessages: return "Claude"
        case .ollamaNative: return "Ollama"
        }
    }

    private func shortReasoningTitle(_ budget: AIReasoningBudget) -> String {
        switch budget {
        case .none: return "极速关闭"
        case .low: return "轻量"
        case .medium: return "标准"
        }
    }

    private func privacyTone(for mode: AIPrivacyMode) -> NetlasTone {
        switch mode {
        case .localOffline: return NetlasTheme.Semantic.success
        case .cloudRedactedPII: return NetlasTheme.Semantic.info
        case .cloudRawTextOnly, .cloudFullMultimodal: return NetlasTheme.Semantic.warning
        }
    }

    private func privacyIcon(for mode: AIPrivacyMode) -> String {
        switch mode {
        case .localOffline: return "lock.shield.fill"
        case .cloudRedactedPII: return "shield.lefthalf.filled"
        case .cloudRawTextOnly: return "doc.text.fill"
        case .cloudFullMultimodal: return "photo.on.rectangle.angled"
        }
    }

    private func privacyTileTitle(for mode: AIPrivacyMode) -> String {
        switch mode {
        case .localOffline: return "本机离线"
        case .cloudRedactedPII: return "云端脱敏 PII"
        case .cloudRawTextOnly: return "云端纯文本"
        case .cloudFullMultimodal: return "云端多模态"
        }
    }

    private func privacyTileSummary(for mode: AIPrivacyMode) -> String {
        switch mode {
        case .localOffline: return "仅调用本机回环服务，数据不出网"
        case .cloudRedactedPII: return "上传前自动脱敏证件/银行/手机并本地回填"
        case .cloudRawTextOnly: return "仅上传 OCR 提取文字，不传图像像素"
        case .cloudFullMultimodal: return "发送压缩关键页图像与原文，适合复杂印章"
        }
    }
}

// MARK: - Refined Role Profile Editor Sheet

private struct AIRoleProfileEditorSheet: View {
    private enum EditorFocus: Hashable {
        case name
        case roleTitle
        case modelOverride
    }

    let store: AppStore
    let isNew: Bool
    let onSave: (AIRoleProfile) -> Void
    let onResetBuiltIn: (UUID) -> Void
    let onDeleteCustom: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draft: AIRoleProfile
    @FocusState private var focusedField: EditorFocus?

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

        ModalSheetChrome {
            HStack(spacing: NetlasTheme.Space.s12) {
                NetlasSettingsIconBadge(
                    systemImage: draft.systemImage,
                    tint: tint,
                    size: 32,
                    cornerRadius: 8,
                    symbolSize: 15
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(isNew ? "新建 AI 角色" : "编辑 AI 角色")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.primary)
                    Text(draft.builtInKind != nil ? "内置专职角色，可自定义提示词与模型覆盖" : "自定义专职 AI 助理")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 6, verticalPadding: 6))
                .help("关闭 (Esc)")
            }
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    NetlasSettingsGroupCard(title: "基本档案") {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("角色名称")
                                    .font(NetlasTheme.TypeScale.caption)
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                NetlasSettingsInputBox(isFocused: focusedField == .name) {
                                    TextField("如：案卷录入助手", text: $draft.name)
                                        .textFieldStyle(.plain)
                                        .font(NetlasTheme.TypeScale.bodySmall)
                                        .focused($focusedField, equals: .name)
                                }
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("职责头衔")
                                    .font(NetlasTheme.TypeScale.caption)
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                NetlasSettingsInputBox(isFocused: focusedField == .roleTitle) {
                                    TextField("如：立案与主体建档", text: $draft.roleTitle)
                                        .textFieldStyle(.plain)
                                        .font(NetlasTheme.TypeScale.bodySmall)
                                        .focused($focusedField, equals: .roleTitle)
                                }
                            }
                        }
                        .padding(14)

                        Divider().opacity(0.45).padding(.leading, 14)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("标识色与图标")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)

                            HStack(spacing: 8) {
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
                                                    Circle()
                                                        .strokeBorder(operatorAvatarColor(hex: hex), lineWidth: 1)
                                                        .padding(-2)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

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
                                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            )
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .strokeBorder(
                                                        isSelected ? tint : NetlasTheme.Stroke.subtle,
                                                        lineWidth: isSelected ? 1 : 0.75
                                                    )
                                            }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(14)
                    }

                    NetlasSettingsGroupCard(title: "系统提示词 (System Prompt)", contentPadding: 12) {
                        TextEditor(text: $draft.systemPrompt)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 108, maxHeight: 148)
                            .padding(8)
                            .background(
                                NetlasTheme.Surface.input,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                            }
                    }

                    NetlasSettingsGroupCard(title: "实体写入权限与模型覆盖") {
                        VStack(alignment: .leading, spacing: 8) {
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
                        .padding(14)

                        Divider().opacity(0.45).padding(.leading, 14)

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("专属端点覆盖")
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

                            VStack(alignment: .leading, spacing: 4) {
                                Text("专属模型 ID 覆盖")
                                    .font(NetlasTheme.TypeScale.caption)
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                NetlasSettingsInputBox(isFocused: focusedField == .modelOverride) {
                                    TextField(
                                        "留空则使用端点默认模型",
                                        text: Binding(
                                            get: { draft.preferredModelOverride ?? "" },
                                            set: { draft.preferredModelOverride = $0.trimmedNonEmpty }
                                        )
                                    )
                                    .textFieldStyle(.plain)
                                    .font(NetlasTheme.TypeScale.bodySmall)
                                    .focused($focusedField, equals: .modelOverride)
                                }
                            }
                        }
                        .padding(14)

                        Divider().opacity(0.45).padding(.leading, 14)

                        HStack(spacing: 12) {
                            Text("思考深度")
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .foregroundStyle(NetlasTheme.Text.primary)

                            CapsuleSegmentedPicker(
                                items: AIReasoningBudget.allCases.map {
                                    .init(value: $0, title: shortBudgetLabel($0))
                                },
                                selection: $draft.defaultReasoningBudget
                            )
                            .padding(2)
                            .background(NetlasTheme.Control.fill, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                            }

                            Spacer()

                            Toggle("启用", isOn: $draft.isEnabled)
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                        .padding(14)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }
        } footer: {
            ModalSheetConfirmFooter(
                primaryTitle: "保存角色",
                primaryDisabled: draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                onCancel: { dismiss() },
                onPrimary: {
                    onSave(draft)
                    dismiss()
                }
            ) {
                if !isNew {
                    if draft.builtInKind != nil {
                        Button("恢复预设") {
                            onResetBuiltIn(draft.id)
                            dismiss()
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                    } else {
                        Button("删除角色") {
                            onDeleteCustom(draft.id)
                            dismiss()
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .destructive, shape: .roundedRect(8)))
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                    }
                }
            }
        }
        .frame(width: 560, height: 600)
    }

    private func shortBudgetLabel(_ budget: AIReasoningBudget) -> String {
        switch budget {
        case .none: return "极速关闭"
        case .low: return "轻量"
        case .medium: return "标准"
        }
    }
}
