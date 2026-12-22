import SwiftUI
import UserNotifications

/// 偏好设置：行业模板、数据备份 / ICS 导出、非 App Store 更新。
struct WorkspaceSettingsSheet: View {
    private struct RedactTarget: Identifiable {
        let id: UUID
        let name: String
    }

    let store: AppStore
    @ObservedObject private var scheduler: ReminderScheduler
    @EnvironmentObject var updater: UpdateService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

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

    var body: some View {
        ModalSheetChrome(footerVerticalPadding: 11) {
            header
        } content: {
            Picker("设置分类", selection: $selectedTab) {
                Text("行业模板").tag(0)
                Text("通知与闹钟").tag(1)
                Text("数据备份与导出").tag(2)
                Text("软件更新").tag(3)
                Label("AI 助手", systemImage: "sparkles").tag(4)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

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
        } footer: {
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 640, height: 680)
        .background(WarmCanvasBackground())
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

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("偏好设置")
                    .font(.system(size: 18, weight: .semibold))
                Text("行业词汇、流程模板、备份与更新")
                    .font(NetlasTheme.TypeScale.bodySmall)
                    .foregroundStyle(.secondary)
            }
            Spacer()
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
                Label("新手引导", systemImage: "sparkles")
            }
            .controlSize(.small)
            .help("重新查看导入、案件集与四个视图的完整引导")
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 5, verticalPadding: 5))
            .help("关闭设置")
        }
    }

    // MARK: - Template

    private var templateTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                OperatorSettingsCard(store: store)

                Text("选择行业后，界面名词、期限标签、文档分类与提醒模板会立即切换；既有数据完整保留。")
                    .font(NetlasTheme.TypeScale.bodySmall)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                WorkspaceTemplateGrid(store: store, footerStyle: .termLines)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前：\(store.data.workspaceTemplate.title)")
                            .font(.system(size: 12, weight: .semibold))
                        Text("\(store.vocabulary.projectNoun) / \(store.vocabulary.codeLabel) / \(store.vocabulary.hardDeadlineLabel)")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("清空为空白工作区…") {
                        showClearConfirm = true
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(
                        role: .destructive,
                        shape: .roundedRect(NetlasTheme.Radius.md),
                        horizontalPadding: NetlasTheme.Space.s12,
                        verticalPadding: NetlasTheme.Space.s6
                    ))
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .disabled(store.data.projects.isEmpty)
                    Button("载入当前行业示范数据…") {
                        showDemoConfirm = true
                    }
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
            .padding(20)
        }
    }

    // MARK: - Backup

    // MARK: - Notifications & Alarm

    private var notificationsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                settingsCard(title: "macOS 系统通知权限", systemImage: "bell.badge.fill") {
                    HStack(spacing: 8) {
                        Text("当前状态")
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(.secondary)
                        Spacer()
                        authorizationBadge
                    }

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
                        .controlSize(.small)
                        Button("刷新状态") {
                            scheduler.refreshAuthorizationStatus()
                        }
                        .controlSize(.small)
                        Spacer()
                    }

                    if !scheduler.canUseNotificationCenter {
                        Text("当前以命令行/测试形态运行，系统通知与 Dock 角标仅在实际 .app 包内生效。")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                settingsCard(title: "每日晨间汇总", systemImage: "sun.horizon.fill") {
                    Toggle("开启每日晨间汇总通知", isOn: $scheduler.dailyBriefingEnabled)
                        .font(NetlasTheme.TypeScale.bodySmall)

                    HStack(spacing: 8) {
                        Text("汇总时间")
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(.secondary)
                        Spacer()
                        HourMinutePicker(
                            hour: $scheduler.dailyBriefingHour,
                            minute: $scheduler.dailyBriefingMinute,
                            minuteOptions: Array(stride(from: 0, to: 60, by: 5)),
                            pickerWidth: 78,
                            disabled: !scheduler.dailyBriefingEnabled
                        )
                    }

                    Text("「当天晨间汇总」提醒与当日到期节点会合并为 1 条晨报，避免早间多条弹窗刷屏。")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                settingsCard(title: "闹钟强提醒", systemImage: "alarm.fill") {
                    Toggle("应用内闹钟播放提示音", isOn: $scheduler.alarmSoundEnabled)
                        .font(NetlasTheme.TypeScale.bodySmall)

                    Toggle("硬死线自动挂载 30/7/1/当日 防线与未确认升级", isOn: $scheduler.autoStatutorySafetyNet)
                        .font(NetlasTheme.TypeScale.bodySmall)

                    Text("切换为硬死线且尚无提醒时自动添加三级提醒，前序未确认则临期自动升格为闹钟。")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("标记为「闹钟强提醒」的规则会以 macOS 时效性通知（Time Sensitive）推送，且应用运行时会在顶部停留提示，需手动确认或推迟。")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                settingsCard(title: "通知通道测试", systemImage: "paperplane.fill") {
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
                        .controlSize(.small)

                        Spacer()
                    }

                    if let feedback = scheduler.lastTestFeedback {
                        Label(feedback, systemImage: "info.circle")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
        }
        .onAppear {
            scheduler.refreshAuthorizationStatus()
        }
    }

    @ViewBuilder
    private var authorizationBadge: some View {
        switch scheduler.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            statusPill("已开启", color: .green)
        case .denied:
            statusPill("已关闭", color: .red)
        case .notDetermined:
            statusPill("未授权", color: .orange)
        @unknown default:
            statusPill("未知", color: .secondary)
        }
    }

    private func statusPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var backupTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let backupStatus {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.green)
                        Text(backupStatus)
                            .font(NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button {
                            self.backupStatus = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("关闭提示")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.green.opacity(0.24), lineWidth: 1)
                    }
                }

                settingsCard(title: "标准案件台账（Excel .xlsx）", systemImage: "tablecells") {
                    Text("导出标准四表规范化台账：汇报精简版（单表「案件总览」，隐藏代理费、事由摘要与内部备注）与全量归档版（案件总览 / 程序与案号明细 / 重要节点与期限日程 / 当事人与办案人员），金额列原生数值格式支持透视表；支持从旧版手工台账一次性结构化迁移导入，整批可 ⌘Z 撤销。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button("导出汇报精简版 (.xlsx)…") {
                                let targets = store.scopedProjects.isEmpty ? store.activeProjects : store.scopedProjects
                                if let url = store.exportStandardLedgerToPanel(preset: .executiveSummary, projects: targets) {
                                    backupStatus = "已导出汇报精简版：\(url.lastPathComponent)"
                                } else {
                                    backupStatus = "已取消导出"
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.scopedProjects.isEmpty && store.activeProjects.isEmpty)

                            Button("导出当前范围全量版 (4表)…") {
                                if let url = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.scopedProjects) {
                                    backupStatus = "已导出当前范围全量版：\(url.lastPathComponent)"
                                } else {
                                    backupStatus = "已取消导出"
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.scopedProjects.isEmpty)
                        }

                        HStack(spacing: 8) {
                            Button("导出全库归档版 (4表)…") {
                                if let url = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.data.projects) {
                                    backupStatus = "已导出全库归档版：\(url.lastPathComponent)"
                                } else {
                                    backupStatus = "已取消导出"
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.data.projects.isEmpty)

                            Button("从旧版手工台账迁移导入 (.xlsx)…") {
                                dismiss()
                                DispatchQueue.main.async {
                                    store.beginLedgerImportFromPanel()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                settingsCard(title: "JSON 备份", systemImage: "externaldrive") {
                    Text("导出完整数据（含案件、节点、关联、提醒、文档书签与行业模板），或从备份恢复。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("导出 JSON 备份…") {
                            if let url = ExportService.exportBackupJSON(store.data) {
                                backupStatus = "已导出：\(url.lastPathComponent)"
                            } else {
                                backupStatus = "已取消导出"
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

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
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                settingsCard(title: "自动安全备份", systemImage: "shield.lefthalf.filled") {
                    Text("自动安全备份目录（保留最近 10 天每日快照与升级前快照）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("在 Finder 中打开备份目录") {
                            store.openBackupsFolder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Spacer()
                        if let lastBackupURL = store.lastBackupURL {
                            Text(lastBackupURL.lastPathComponent)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }

                auditLogArchiveCard

                settingsCard(title: "日历导出", systemImage: "calendar") {
                    Text("将所有未完成的硬死线与定时事项导出为 RFC 5545 .ics，可导入日历 App。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("导出重要期限到日历 (.ics)…") {
                        if let url = ExportService.exportDeadlinesICS(
                            nodes: store.data.nodes,
                            projects: store.data.projects
                        ) {
                            backupStatus = "已导出：\(url.lastPathComponent)"
                        } else {
                            backupStatus = "已取消导出"
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                settingsCard(title: "日历同步（系统日历）", systemImage: "calendar.badge.checkmark") {
                    Text("将法定死线节点直接写入系统日历「Netlas」：改期、改名自动同步更新；删除节点或取消法定死线时自动删除对应事件。上方 .ics 导出仍保留，适合一次性分享。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    switch store.calendarAuthState {
                    case .fullAccess:
                        HStack(spacing: 8) {
                            Label("已授权完全访问，同步已启用", systemImage: "checkmark.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("立即同步") {
                                store.syncCalendarNow()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        if let syncDate = store.calendarLastSyncDate {
                            Text("上次同步：\(syncDate.formatted(date: .abbreviated, time: .shortened)) · 日历「Netlas」中共 \(store.calendarSyncedCount) 个事件")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    case .notDetermined:
                        Text("尚未授权日历访问。点击下方按钮后系统会弹出授权询问；允许后同步自动启用。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("请求授权并启用同步") {
                            store.requestCalendarAccess()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    case .denied, .restricted:
                        Text("日历访问未开启，同步已暂停。请在「系统设置 → 隐私与安全性 → 日历」中允许 Netlas 完全访问。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("打开系统设置") {
                            openCalendarPrivacySettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    case .writeOnly:
                        Text("当前为「仅添加事件」权限，无法更新或删除已同步的事件。请在「系统设置 → 隐私与安全性 → 日历」中改为完全访问。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("打开系统设置") {
                            openCalendarPrivacySettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let syncError = store.calendarLastSyncError {
                        Label(syncError, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(20)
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

        return settingsCard(title: "操作记录与防篡改归档", systemImage: "clock.arrow.circlepath") {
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
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("关闭提示") {
                            store.auditStore.dismissDiskRecoveryIssue()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(9)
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
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .monospacedDigit()
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Spacer()
                statusPill(
                    verification.isValid ? "哈希链完整" : "校验异常 #\(verification.firstBrokenSequence ?? 0)",
                    color: verification.isValid ? .teal : .red
                )
            }

            if !verification.isValid, let reason = verification.failureReason {
                Text(reason)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                HStack(spacing: NetlasTheme.Space.s8) {
                    Button("立即校验完整性") {
                        let result = store.verifyAuditIntegrity()
                        auditVerification = result
                        backupStatus = result.isValid
                            ? "SHA-256 链式校验通过（共校验 \(result.verifiedRecordCount) 条记录）"
                            : "校验异常：\(result.failureReason ?? "序号 \(result.firstBrokenSequence ?? 0)")"
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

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
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(entryCount == 0)
                }

                HStack(spacing: NetlasTheme.Space.s8) {
                    Button("归档裁剪（仅保留最近 500 条）") {
                        showPruneConfirm = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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

    // MARK: - Update

    private var updateTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                settingsCard(title: "软件更新（GitHub Releases）", systemImage: "arrow.triangle.2.circlepath") {
                    HStack {
                        Text("当前版本")
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("v\(updater.currentVersion)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    }

                    HStack {
                        Text("发布渠道")
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(UpdateService.githubOwner)/\(UpdateService.githubRepo)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    Toggle("自动定时检查更新", isOn: $updater.autoCheckEnabled)
                        .font(NetlasTheme.TypeScale.bodySmall)

                    HStack {
                        Text("检查频率")
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("检查频率", selection: $updater.autoCheckInterval) {
                            ForEach(AutoCheckInterval.allCases) { interval in
                                Text(interval.label).tag(interval)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 116)
                        .disabled(!updater.autoCheckEnabled)
                    }

                    HStack {
                        Text("上次检查")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let checked = updater.lastCheckedAt {
                            Text(DateFormats.shortWithTime.string(from: checked))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("尚未检查")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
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
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()
                    }

                    updateStatusView
                }

                settingsCard(title: "版本更新内容", systemImage: "sparkles.rectangle.stack") {
                    changelogEntryView(ReleaseChangelog.latest)
                    let olderEntries = Array(ReleaseChangelog.entries.dropFirst())
                    if !olderEntries.isEmpty {
                        Divider().opacity(0.5)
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

                Text("更新包会下载到临时目录并校验 SHA-256；仅当当前 App 位于可写 .app 包内时才会原地替换并重启。")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .padding(20)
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
                    .monospacedDigit()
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
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .upToDate(let current):
            Label("已是最新版本（\(current)）", systemImage: "checkmark.seal")
                .font(.system(size: 11))
                .foregroundStyle(.green)
        case .available(let info):
            VStack(alignment: .leading, spacing: 8) {
                Label("发现新版本 \(info.version)", systemImage: "sparkles")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(Color.accentColor)
                if !info.notes.isEmpty {
                    ScrollView {
                        Text(info.notes)
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .background(
                        NetlasTheme.Surface.input,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                    }
                }
                Button("下载并安装更新") {
                    updater.downloadAndStage(info)
                }
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                Text("正在下载更新… \(Int(progress * 100))%")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                ProgressView(value: progress)
            }
        case .readyToInstall(let stagedAppURL, _):
            VStack(alignment: .leading, spacing: 8) {
                Label("更新已就绪", systemImage: "checkmark.circle")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(.green)
                Button("重启完成更新") {
                    updater.installAndRelaunch(stagedAppURL: stagedAppURL)
                }
                .buttonStyle(.borderedProminent)
            }
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Shared chrome

    private func settingsCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: systemImage)
                .font(NetlasTheme.TypeScale.bodySemibold)
            content()
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }
}
