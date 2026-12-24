import SwiftUI
import UserNotifications

// MARK: - Shared macOS 26 Tahoe Settings Primitives

struct NetlasSettingsIconBadge: View {
    let systemImage: String
    let topColor: Color
    let bottomColor: Color
    var size: CGFloat = 24
    var cornerRadius: CGFloat = 6
    var symbolSize: CGFloat = 12

    init(
        systemImage: String,
        tint: Color,
        secondaryTint: Color? = nil,
        size: CGFloat = 24,
        cornerRadius: CGFloat = 6,
        symbolSize: CGFloat = 12
    ) {
        self.systemImage = systemImage
        self.topColor = tint
        self.bottomColor = secondaryTint ?? tint.opacity(0.76)
        self.size = size
        self.cornerRadius = cornerRadius
        self.symbolSize = symbolSize
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [topColor, bottomColor],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: systemImage)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
        }
    }
}

struct NetlasSettingsGroupCard<Content: View>: View {
    let title: String?
    let trailing: AnyView?
    let contentPadding: CGFloat
    let content: Content

    @Environment(\.colorScheme) private var colorScheme

    init(
        title: String? = nil,
        trailing: AnyView? = nil,
        contentPadding: CGFloat = 0,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.trailing = trailing
        self.contentPadding = contentPadding
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            if title != nil || trailing != nil {
                HStack(alignment: .center, spacing: NetlasTheme.Space.s8) {
                    if let title {
                        Text(title)
                            .font(NetlasTheme.TypeScale.bodySmallSemibold)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .padding(.leading, 4)
                    }
                    Spacer(minLength: 0)
                    if let trailing {
                        trailing
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(contentPadding)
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
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.16 : 0.04),
                radius: 4,
                y: 1
            )
        }
    }
}

struct NetlasSettingsInputBox<Content: View>: View {
    let isFocused: Bool
    let minHeight: CGFloat
    let content: Content

    init(
        isFocused: Bool = false,
        minHeight: CGFloat = 30,
        @ViewBuilder content: () -> Content
    ) {
        self.isFocused = isFocused
        self.minHeight = minHeight
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        content
            .padding(.horizontal, 10)
            .frame(minHeight: minHeight)
            .background(NetlasTheme.Surface.input, in: shape)
            .overlay {
                shape.strokeBorder(
                    isFocused ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle,
                    lineWidth: isFocused ? 1.25 : 0.75
                )
            }
    }
}

// MARK: - Split-Pane Settings Window

/// 偏好设置：macOS 26 Tahoe 分栏设置窗口（严格保留 tab tag 0...4 兼容性）。
struct WorkspaceSettingsSheet: View {
    private struct RedactTarget: Identifiable {
        let id: UUID
        let name: String
    }

    private struct SettingsNavItem: Identifiable {
        let tag: Int
        let title: String
        let subtitle: String
        let systemImage: String
        let tint: Color
        let secondaryTint: Color?

        var id: Int { tag }
    }

    private static let navItems: [SettingsNavItem] = [
        SettingsNavItem(
            tag: 0,
            title: "工作区与身份",
            subtitle: "操作人署名、行业词汇体系与示范数据管理",
            systemImage: "briefcase.fill",
            tint: Color(red: 0.18, green: 0.48, blue: 0.88),
            secondaryTint: Color(red: 0.12, green: 0.36, blue: 0.76)
        ),
        SettingsNavItem(
            tag: 4,
            title: "AI 助手与角色",
            subtitle: "配置大模型服务端点、隐私边界与专职识别角色",
            systemImage: "sparkles",
            tint: Color(red: 0.44, green: 0.34, blue: 0.88),
            secondaryTint: Color(red: 0.62, green: 0.32, blue: 0.86)
        ),
        SettingsNavItem(
            tag: 1,
            title: "通知与闹钟",
            subtitle: "系统通知权限、每日晨间汇总与硬死线闹钟防线",
            systemImage: "bell.badge.fill",
            tint: Color(red: 0.90, green: 0.52, blue: 0.14),
            secondaryTint: Color(red: 0.78, green: 0.38, blue: 0.08)
        ),
        SettingsNavItem(
            tag: 2,
            title: "数据与审计安全",
            subtitle: "Excel 台账、JSON 备份、SHA-256 审计链与系统日历同步",
            systemImage: "externaldrive.fill",
            tint: Color(red: 0.14, green: 0.62, blue: 0.42),
            secondaryTint: Color(red: 0.09, green: 0.48, blue: 0.32)
        ),
        SettingsNavItem(
            tag: 3,
            title: "软件更新",
            subtitle: "检查 GitHub Releases 新版本与完整更新日志",
            systemImage: "arrow.down.circle.fill",
            tint: Color(red: 0.12, green: 0.58, blue: 0.68),
            secondaryTint: Color(red: 0.08, green: 0.44, blue: 0.56)
        ),
    ]

    let store: AppStore
    @ObservedObject private var scheduler: ReminderScheduler
    @EnvironmentObject var updater: UpdateService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedTab = 0
    @State private var showDemoConfirm = false
    @State private var showClearConfirm = false
    @State private var backupStatus: String?
    @State private var auditVerification: AuditChainVerificationResult?
    @State private var showPruneConfirm = false
    @State private var pendingRedactTarget: RedactTarget?

    init(store: AppStore, initialTab: Int = 0) {
        self.store = store
        self.scheduler = store.reminderScheduler
        _selectedTab = State(initialValue: initialTab)
    }

    private var activeNavItem: SettingsNavItem {
        Self.navItems.first(where: { $0.tag == selectedTab }) ?? Self.navItems[0]
    }

    private var activeAIPrivacyDotColor: Color {
        let mode = store.aiController.useOfflineHeuristicOnly
            ? .localOffline
            : (store.aiProfileStore.activeEndpoint?.privacyMode ?? .localOffline)
        switch mode {
        case .localOffline: return NetlasTheme.Semantic.success.foreground
        case .cloudRedactedPII: return NetlasTheme.Semantic.info.foreground
        case .cloudRawTextOnly, .cloudFullMultimodal: return NetlasTheme.Semantic.warning.foreground
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            leftNavigationRail
                .frame(width: 204)

            Rectangle()
                .fill(NetlasTheme.Stroke.subtle.opacity(0.55))
                .frame(width: 0.75)

            rightDetailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 780, height: 620)
        .netlasLiquidGlassSheet()
        .workspaceResetDialogs(
            store: store,
            showDemo: $showDemoConfirm,
            showClear: $showClearConfirm,
            demoMessage: "当前所有\(store.vocabulary.projectNoun)、节点、关联与提醒将被示范数据替换。可使用 ⌘Z 撤销。",
            onDemoLoaded: { backupStatus = "已载入「\(store.data.workspaceTemplate.title)」示范数据" },
            onCleared: { dismiss() }
        )
        .confirmationDialog(
            "归档裁剪操作记录？",
            isPresented: $showPruneConfirm,
            titleVisibility: .visible
        ) {
            Button("仅保留最近 500 条", role: .destructive) {
                let pruned = store.pruneAuditHistory(keepingMaxEntries: 500)
                auditVerification = store.verifyAuditIntegrity()
                backupStatus = "已归档裁剪 \(pruned) 条早期操作记录，当前保留 \(store.auditStore.entries.count) 条（哈希链连续）"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("裁剪会生成密码学检查点以锚定前置哈希，保留最近 500 条完整记录。")
        }
        .confirmationDialog(
            "脱敏抹除「\(pendingRedactTarget?.name ?? "")」的历史记录？",
            isPresented: Binding(
                get: { pendingRedactTarget != nil },
                set: { if !$0 { pendingRedactTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("永久脱敏抹除", role: .destructive) {
                if let target = pendingRedactTarget {
                    let count = store.redactProjectAuditHistory(projectID: target.id)
                    auditVerification = store.verifyAuditIntegrity()
                    backupStatus = count > 0
                        ? "已脱敏抹除「\(target.name)」的 \(count) 条涉密历史记录（SHA-256 链校验保留）"
                        : "「\(target.name)」当前没有可脱敏的活跃历史记录"
                }
                pendingRedactTarget = nil
            }
            Button("取消", role: .cancel) {
                pendingRedactTarget = nil
            }
        } message: {
            Text("该操作不可逆：所有涉及该\(store.vocabulary.projectNoun)的明文变动与快照将被永久抹除，仅保留哈希链校验结构。")
        }
    }

    // MARK: - Left Navigation Rail

    private var leftNavigationRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("偏好设置")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.primary)
                Text("Netlas")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 14)

            VStack(spacing: 4) {
                ForEach(Self.navItems) { item in
                    SettingsNavRailRow(
                        title: item.title,
                        systemImage: item.systemImage,
                        tint: item.tint,
                        secondaryTint: item.secondaryTint,
                        isSelected: selectedTab == item.tag,
                        statusDotColor: item.tag == 4 ? activeAIPrivacyDotColor : nil,
                        onSelect: { selectedTab = item.tag }
                    )
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 12)

            Divider()
                .opacity(0.45)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

            VStack(alignment: .leading, spacing: 6) {
                Button {
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(320))
                        // 第一步高亮的是顶部视图切换器：先回到有该工具栏的工作视图，
                        // 否则停在提醒总览/人员库时锚点不存在，只能退化成兜底卡片。
                        store.requestedView = .network
                        store.showOnboardingSheet = true
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("新手引导")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .ghost,
                    shape: .roundedRect(8),
                    horizontalPadding: 8,
                    verticalPadding: 6,
                    fillsWidth: true
                ))
                .help("重新查看导入、案件集与四个视图的完整引导")

                Text("v\(updater.currentVersion)")
                    .font(NetlasTheme.TypeScale.monoCaption)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                    .padding(.horizontal, 8)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
        .frame(maxHeight: .infinity)
        .background(
            NetlasTheme.Surface.headerBar.opacity(colorScheme == .dark ? 0.42 : 0.48)
        )
    }

    // MARK: - Right Detail Pane

    private var rightDetailPane: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: NetlasTheme.Space.s12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(activeNavItem.title)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.primary)
                    Text(activeNavItem.subtitle)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .ghost,
                    shape: .circle,
                    horizontalPadding: 6,
                    verticalPadding: 6
                ))
                .keyboardShortcut(.cancelAction)
                .help("关闭偏好设置 (Esc)")
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .background(NetlasTheme.Surface.headerBar.opacity(0.24))

            Rectangle()
                .fill(NetlasTheme.Stroke.subtle.opacity(0.55))
                .frame(height: 0.75)

            Group {
                switch selectedTab {
                case 0: templateTab
                case 1: notificationsTab
                case 2: backupTab
                case 3: updateTab
                case 4: AISettingsView(store: store)
                default: updateTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Tab 0: 工作区与身份

    private var templateTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                OperatorSettingsCard(store: store)

                NetlasSettingsGroupCard(title: "行业模板与词汇体系", contentPadding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("选择行业后，界面名词、期限标签、文档分类与提醒模板会立即切换；既有数据完整保留。")
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        WorkspaceTemplateGrid(store: store, footerStyle: .termLines)
                    }
                }

                NetlasSettingsGroupCard(title: "工作区数据管理") {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前模板：\(store.data.workspaceTemplate.title)")
                                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                .foregroundStyle(NetlasTheme.Text.primary)
                            Text("\(store.vocabulary.projectNoun) · \(store.vocabulary.codeLabel) · \(store.vocabulary.hardDeadlineLabel)")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("载入示范数据…") {
                            showDemoConfirm = true
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                        .font(NetlasTheme.TypeScale.bodySmallMedium)

                        Button("清空工作区…") {
                            showClearConfirm = true
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .destructive, shape: .roundedRect(8)))
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                        .disabled(store.data.projects.isEmpty)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
    }

    // MARK: - Tab 1: 通知与闹钟

    private var notificationsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                NetlasSettingsGroupCard(title: "macOS 系统通知权限") {
                    HStack(spacing: 10) {
                        Text("当前授权状态")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        Spacer()
                        authorizationBadge
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().opacity(0.45).padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if scheduler.authorizationStatus == .notDetermined {
                                Button("请求权限") {
                                    scheduler.requestAuthorizationIfNeeded()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            Button("打开系统通知设置") {
                                scheduler.openSystemNotificationSettings()
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)

                            Button("刷新状态") {
                                scheduler.refreshAuthorizationStatus()
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)

                            Spacer()
                        }

                        if !scheduler.canUseNotificationCenter {
                            Text("当前以命令行/测试形态运行，系统通知与 Dock 角标仅在实际 .app 包内生效。")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }

                NetlasSettingsGroupCard(title: "每日晨间汇总") {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开启每日晨间汇总通知")
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .foregroundStyle(NetlasTheme.Text.primary)
                            Text("「当天晨间汇总」提醒与当日到期节点会合并为 1 条晨报，避免早间多条弹窗刷屏。")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: $scheduler.dailyBriefingEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().opacity(0.45).padding(.leading, 14)

                    HStack(spacing: 10) {
                        Text("汇总发送时间")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        Spacer()
                        HourMinutePicker(
                            hour: $scheduler.dailyBriefingHour,
                            minute: $scheduler.dailyBriefingMinute,
                            minuteOptions: Array(stride(from: 0, to: 60, by: 5)),
                            pickerWidth: 78,
                            disabled: !scheduler.dailyBriefingEnabled
                        )
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                NetlasSettingsGroupCard(title: "闹钟强提醒与法定死线防线") {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("应用内闹钟播放提示音")
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .foregroundStyle(NetlasTheme.Text.primary)
                            Text("标记为「闹钟强提醒」的规则会以 macOS 时效性通知推送，并在应用顶部停留，需手动确认或推迟。")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: $scheduler.alarmSoundEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().opacity(0.45).padding(.leading, 14)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("硬死线自动挂载 30/7/1/当日 防线与未确认升级")
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .foregroundStyle(NetlasTheme.Text.primary)
                            Text("切换为硬死线且尚无提醒时自动添加三级提醒，前序未确认则临期自动升格为闹钟。")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: $scheduler.autoStatutorySafetyNet)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }

                NetlasSettingsGroupCard(title: "通知通道测试", contentPadding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button("发送测试系统通知") {
                                scheduler.sendTestNotification()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("预览应用内闹钟横幅") {
                                store.triggerSampleAlarmPreview()
                                dismiss()
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)

                            Spacer()
                        }

                        if let feedback = scheduler.lastTestFeedback {
                            Label(feedback, systemImage: "info.circle")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
        .onAppear {
            scheduler.refreshAuthorizationStatus()
        }
    }

    @ViewBuilder
    private var authorizationBadge: some View {
        switch scheduler.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            NetlasPill(text: "已开启", style: .tone(NetlasTheme.Semantic.success), size: .regular)
        case .denied:
            NetlasPill(text: "已关闭", style: .tone(NetlasTheme.Semantic.overdue), size: .regular)
        case .notDetermined:
            NetlasPill(text: "未授权", style: .tone(NetlasTheme.Semantic.warning), size: .regular)
        @unknown default:
            NetlasPill(text: "未知", style: .subtle, size: .regular)
        }
    }

    // MARK: - Tab 2: 数据与审计安全

    private var backupTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let backupStatus {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                        Text(backupStatus)
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button {
                            self.backupStatus = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(NetlasTheme.Text.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("关闭提示")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        NetlasTheme.Semantic.success.background,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(NetlasTheme.Semantic.success.border, lineWidth: 0.75)
                    }
                }

                NetlasSettingsGroupCard(title: "标准案件台账（Excel .xlsx）", contentPadding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("导出标准四表规范化台账（汇报精简版与全量归档版），金额列原生数值格式支持透视表；支持从旧版手工台账一次性结构化迁移导入，整批可 ⌘Z 撤销。")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Button("导出汇报精简版 (.xlsx)…") {
                                let targets = store.scopedProjects.isEmpty ? store.activeProjects : store.scopedProjects
                                if let url = store.exportStandardLedgerToPanel(preset: .executiveSummary, projects: targets) {
                                    backupStatus = "已导出汇报精简版：\(url.lastPathComponent)"
                                } else {
                                    backupStatus = "已取消导出"
                                }
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .disabled(store.scopedProjects.isEmpty && store.activeProjects.isEmpty)

                            Button("当前范围全量版 (4表)…") {
                                if let url = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.scopedProjects) {
                                    backupStatus = "已导出当前范围全量版：\(url.lastPathComponent)"
                                } else {
                                    backupStatus = "已取消导出"
                                }
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .disabled(store.scopedProjects.isEmpty)
                        }

                        HStack(spacing: 8) {
                            Button("全库归档版 (4表)…") {
                                if let url = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.data.projects) {
                                    backupStatus = "已导出全库归档版：\(url.lastPathComponent)"
                                } else {
                                    backupStatus = "已取消导出"
                                }
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .disabled(store.data.projects.isEmpty)

                            Button("从旧版手工台账迁移导入 (.xlsx)…") {
                                dismiss()
                                DispatchQueue.main.async {
                                    store.beginLedgerImportFromPanel()
                                }
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .accent, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                        }
                    }
                }

                NetlasSettingsGroupCard(title: "JSON 备份与自动快照") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("导出完整数据（含案件、节点、关联、提醒、文档书签与行业模板），或从备份恢复。")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Button("导出 JSON 备份…") {
                                if let url = ExportService.exportBackupJSON(store.data) {
                                    backupStatus = "已导出：\(url.lastPathComponent)"
                                } else {
                                    backupStatus = "已取消导出"
                                }
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)

                            Button("从 JSON 恢复…") {
                                do {
                                    if let imported = try ExportService.importBackupJSON() {
                                        store.importBackup(imported)
                                        backupStatus = store.lastError ?? "已恢复备份（可使用 ⌘Z 撤销）"
                                    } else {
                                        backupStatus = "已取消恢复"
                                    }
                                } catch {
                                    backupStatus = error.localizedDescription
                                }
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    Divider().opacity(0.45).padding(.leading, 14)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动安全备份目录")
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .foregroundStyle(NetlasTheme.Text.primary)
                            Text(
                                store.lastBackupURL.map { "保留最近 10 天每日快照 · 最新：\($0.lastPathComponent)" }
                                    ?? "保留最近 10 天每日快照与升级前快照"
                            )
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Button("在 Finder 中打开") {
                            store.openBackupsFolder()
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }

                auditLogArchiveCard

                NetlasSettingsGroupCard(title: "日历导出与系统日历同步") {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("一次性导出为日历文件 (.ics)")
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .foregroundStyle(NetlasTheme.Text.primary)
                            Text("导出所有未完成硬死线与定时事项为 RFC 5545 .ics。")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("导出 (.ics)…") {
                            if let url = ExportService.exportDeadlinesICS(
                                nodes: store.data.nodes,
                                projects: store.data.projects
                            ) {
                                backupStatus = "已导出：\(url.lastPathComponent)"
                            } else {
                                backupStatus = "已取消导出"
                            }
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().opacity(0.45).padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("将法定死线节点直接写入系统日历「Netlas」，改期、改名与删除自动同步。")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        switch store.calendarAuthState {
                        case .fullAccess:
                            HStack(spacing: 8) {
                                Label("已授权完全访问，同步已启用", systemImage: "checkmark.circle.fill")
                                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                                    .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                                Spacer()
                                Button("立即同步") {
                                    store.syncCalendarNow()
                                }
                                .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                            }
                            if let syncDate = store.calendarLastSyncDate {
                                Text("上次同步：\(syncDate.formatted(date: .abbreviated, time: .shortened)) · 日历「Netlas」中共 \(store.calendarSyncedCount) 个事件")
                                    .font(NetlasTheme.TypeScale.captionRegular)
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                            }
                        case .notDetermined:
                            Button("请求授权并启用系统日历同步") {
                                store.requestCalendarAccess()
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .accent, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                        case .denied, .restricted:
                            HStack(spacing: 8) {
                                Text("日历访问未开启，请在系统设置中允许 Netlas 完全访问。")
                                    .font(NetlasTheme.TypeScale.captionRegular)
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                Spacer()
                                Button("打开系统设置") {
                                    openCalendarPrivacySettings()
                                }
                                .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                            }
                        case .writeOnly:
                            HStack(spacing: 8) {
                                Text("当前为「仅添加事件」权限，需在系统设置改为完全访问。")
                                    .font(NetlasTheme.TypeScale.captionRegular)
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                Spacer()
                                Button("打开系统设置") {
                                    openCalendarPrivacySettings()
                                }
                                .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                            }
                        }

                        if let syncError = store.calendarLastSyncError {
                            Label(syncError, systemImage: "exclamationmark.triangle")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
        .onAppear {
            store.refreshCalendarStatus()
            auditVerification = store.verifyAuditIntegrity()
        }
        .onChange(of: store.auditStore.auditRevision) { _, _ in
            auditVerification = store.verifyAuditIntegrity()
        }
    }

    private var auditLogArchiveCard: some View {
        let _ = store.auditStore.auditRevision
        let verification = auditVerification ?? store.verifyAuditIntegrity()
        let entryCount = store.auditStore.entries.count
        let fileSizeText = ByteCountFormatter.string(
            fromByteCount: store.auditStore.logFileSizeBytes,
            countStyle: .file
        )
        let activeProjects = store.data.projects.filter { !$0.isArchived }
        let archivedProjects = store.data.projects.filter(\.isArchived)
        let historicalProjects = store.auditStore.redactableHistoricalProjects(
            excludingLiveProjectIDs: Set(store.data.projects.map(\.id))
        )

        return NetlasSettingsGroupCard(title: "操作记录与防篡改审计链", contentPadding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                if let issue = store.auditStore.diskRecoveryIssue {
                    VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: NetlasTheme.Space.s8) {
                            Button("打开备份目录") {
                                store.openBackupsFolder()
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.caption)

                            Button("关闭提示") {
                                store.auditStore.dismissDiskRecoveryIssue()
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.caption)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        NetlasTheme.Semantic.warning.background,
                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                            .strokeBorder(NetlasTheme.Semantic.warning.border, lineWidth: 0.75)
                    }
                }

                HStack(spacing: NetlasTheme.Space.s8) {
                    Text("共 \(entryCount) 条记录 · 日志体积 \(fileSizeText)")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .netlasNumeric()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    Spacer()
                    NetlasPill(
                        text: verification.isValid ? "SHA-256 链完整" : "校验异常 #\(verification.firstBrokenSequence ?? 0)",
                        style: .tone(verification.isValid ? NetlasTheme.Semantic.success : NetlasTheme.Semantic.overdue),
                        size: .regular
                    )
                }

                if !verification.isValid, let reason = verification.failureReason {
                    Text(reason)
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button("立即校验完整性") {
                        let result = store.verifyAuditIntegrity()
                        auditVerification = result
                        backupStatus = result.isValid
                            ? "SHA-256 链式校验通过（共校验 \(result.verifiedRecordCount) 条记录）"
                            : "校验异常：\(result.failureReason ?? "序号 \(result.firstBrokenSequence ?? 0)")"
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                    .font(NetlasTheme.TypeScale.bodySmallMedium)

                    Button("导出操作记录 (.json)…") {
                        do {
                            let json = try store.auditStore.exportEntriesJSON(includeInternalSnapshots: false)
                            if let url = ExportService.exportAuditLogJSON(json) {
                                backupStatus = "已导出操作记录：\(url.lastPathComponent)"
                            } else {
                                backupStatus = "已取消导出"
                            }
                        } catch {
                            backupStatus = "导出失败：\(error.localizedDescription)"
                        }
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .disabled(entryCount == 0)
                }

                HStack(spacing: 8) {
                    Button("归档裁剪（仅保留最近 500 条）") {
                        showPruneConfirm = true
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .disabled(entryCount <= 500)

                    Menu("按案件脱敏清除涉密历史…") {
                        if !activeProjects.isEmpty {
                            Section("在办\(store.vocabulary.projectNoun)") {
                                ForEach(activeProjects) { project in
                                    Button(project.name) {
                                        pendingRedactTarget = RedactTarget(id: project.id, name: project.name)
                                    }
                                }
                            }
                        }
                        if !archivedProjects.isEmpty {
                            Section("已归档\(store.vocabulary.projectNoun)") {
                                ForEach(archivedProjects) { project in
                                    Button(project.name) {
                                        pendingRedactTarget = RedactTarget(id: project.id, name: project.name)
                                    }
                                }
                            }
                        }
                        if !historicalProjects.isEmpty {
                            Section("已删除的历史\(store.vocabulary.projectNoun)") {
                                ForEach(historicalProjects, id: \.id) { item in
                                    Button(item.name) {
                                        pendingRedactTarget = RedactTarget(id: item.id, name: item.name)
                                    }
                                }
                            }
                        }
                    }
                    .controlSize(.small)
                    .disabled((store.data.projects.isEmpty && historicalProjects.isEmpty) || entryCount == 0)
                }
            }
        }
    }

    private func openCalendarPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            openURL(url)
        }
    }

    // MARK: - Tab 3: 软件更新

    private var updateTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                NetlasSettingsGroupCard(title: "版本与更新通道") {
                    HStack {
                        Text("当前版本")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        Spacer()
                        Text("v\(updater.currentVersion)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(NetlasTheme.Text.primary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Divider().opacity(0.45).padding(.leading, 14)

                    HStack {
                        Text("发布渠道")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        Spacer()
                        Text("\(UpdateService.githubOwner)/\(UpdateService.githubRepo)")
                            .font(NetlasTheme.TypeScale.monoCaption)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Divider().opacity(0.45).padding(.leading, 14)

                    HStack {
                        Text("自动定时检查更新")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        Spacer()
                        Toggle("", isOn: $updater.autoCheckEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Divider().opacity(0.45).padding(.leading, 14)

                    HStack {
                        Text("检查频率")
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        Spacer()
                        Picker("检查频率", selection: $updater.autoCheckInterval) {
                            ForEach(AutoCheckInterval.allCases) { interval in
                                Text(interval.label).tag(interval)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 124)
                        .disabled(!updater.autoCheckEnabled)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Divider().opacity(0.45).padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("上次检查")
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            Spacer()
                            if let checked = updater.lastCheckedAt {
                                Text(DateFormats.shortWithTime.string(from: checked))
                                    .font(NetlasTheme.TypeScale.captionRegular)
                                    .netlasNumeric()
                                    .foregroundStyle(NetlasTheme.Text.secondary)
                            } else {
                                Text("尚未检查")
                                    .font(NetlasTheme.TypeScale.captionRegular)
                                    .foregroundStyle(NetlasTheme.Text.tertiary)
                            }
                        }

                        HStack(spacing: 8) {
                            Button("立即检查更新") {
                                updater.checkForUpdates()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("查看 GitHub Releases") {
                                NSWorkspace.shared.open(UpdateService.releasesPageURL)
                            }
                            .buttonStyle(NetlasInteractiveButtonStyle(role: .subtle, shape: .roundedRect(8)))
                            .font(NetlasTheme.TypeScale.bodySmallMedium)

                            Spacer()
                        }

                        updateStatusView
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }

                NetlasSettingsGroupCard(title: "版本更新内容", contentPadding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        changelogEntryView(ReleaseChangelog.latest)
                        let olderEntries = Array(ReleaseChangelog.entries.dropFirst())
                        if !olderEntries.isEmpty {
                            Divider().opacity(0.45)
                            DisclosureGroup(
                                "历史版本（\(olderEntries.map { "v\($0.version)" }.joined(separator: "、"))）"
                            ) {
                                VStack(alignment: .leading, spacing: 14) {
                                    ForEach(olderEntries) { entry in
                                        changelogEntryView(entry)
                                    }
                                }
                                .padding(.top, 8)
                            }
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                        }
                    }
                }

                Text("更新包会下载到临时目录并校验 SHA-256；仅当当前 App 位于可写 .app 包内时才会原地替换并重启。")
                    .font(NetlasTheme.TypeScale.captionCompactRegular)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
    }

    private var normalizedCurrentVersion: String {
        var version = updater.currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if version.hasPrefix("v") || version.hasPrefix("V") {
            version.removeFirst()
        }
        return version
    }

    private func changelogEntryView(_ entry: ReleaseChangelogEntry) -> some View {
        let isCurrent = entry.version == normalizedCurrentVersion
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                NetlasPill(
                    text: "v\(entry.version)",
                    style: isCurrent ? .tinted(Color.accentColor) : .subtle,
                    size: .compact
                )
                if isCurrent {
                    NetlasPill(text: "当前版本", style: .tinted(Color.accentColor), size: .compact)
                }
                Spacer(minLength: 6)
                Text(entry.date)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .netlasNumeric()
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            Text(entry.headline)
                .font(NetlasTheme.TypeScale.bodyMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(entry.highlights) { highlight in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            NetlasPill(text: highlight.category, style: .subtle, size: .compact)
                            Text(highlight.title)
                                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                .foregroundStyle(NetlasTheme.Text.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(highlight.detail)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            Label("正在检查更新…", systemImage: "arrow.triangle.2.circlepath")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
        case .upToDate(let current):
            Label("已是最新版本（\(current)）", systemImage: "checkmark.seal.fill")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Semantic.success.foreground)
        case .available(let info):
            VStack(alignment: .leading, spacing: 8) {
                Label("发现新版本 \(info.version)", systemImage: "sparkles")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(Color.accentColor)
                if !info.notes.isEmpty {
                    ScrollView {
                        Text(info.notes)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .background(
                        NetlasTheme.Surface.input,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                    }
                }
                Button("下载并安装更新") {
                    updater.downloadAndStage(info)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                Text("正在下载更新… \(Int(progress * 100))%")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .netlasNumeric()
                    .foregroundStyle(NetlasTheme.Text.secondary)
                ProgressView(value: progress)
            }
        case .readyToInstall(let stagedAppURL, _):
            VStack(alignment: .leading, spacing: 8) {
                Label("更新已就绪", systemImage: "checkmark.circle.fill")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                Button("重启完成更新") {
                    updater.installAndRelaunch(stagedAppURL: stagedAppURL)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SettingsNavRailRow: View {
    let title: String
    let systemImage: String
    let tint: Color
    let secondaryTint: Color?
    let isSelected: Bool
    let statusDotColor: Color?
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                NetlasSettingsIconBadge(
                    systemImage: systemImage,
                    tint: tint,
                    secondaryTint: secondaryTint,
                    size: 24,
                    cornerRadius: 6,
                    symbolSize: 12
                )

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : NetlasTheme.Text.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let statusDotColor {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                rowBackground,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(NetlasTheme.Motion.hover, value: isHovered)
    }

    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.14)
        }
        if isHovered {
            return NetlasTheme.Control.hover
        }
        return .clear
    }
}
